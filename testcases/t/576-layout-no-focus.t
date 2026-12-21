#!perl
# vim:ts=4:sw=4:expandtab
#
# Please read the following documents before working on tests:
# • https://build.i3wm.org/docs/testsuite.html
#   (or docs/testsuite)
#
# • https://build.i3wm.org/docs/lib-i3test.html
#   (alternatively: perldoc ./testcases/lib/i3test.pm)
#
# • https://build.i3wm.org/docs/ipc.html
#   (or docs/ipc)
#
# • https://i3wm.org/downloads/modern_perl_a4.pdf
#   (unless you are already familiar with Perl)
#
# A window matching a no_focus rule that fills a placeholder does not take
# focus, even when the placeholder's container was focused by the pointer
# (focus_follows_mouse) or by a focus command. Under tabbed or stacked parents
# the filled container stays the visible child. The first window exemption
# still applies, and placeholders count as windows for it.
# Ticket: #6591
use i3test i3_config => <<EOT;
# i3 config file (v4)
font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1

fake-outputs 1000x1000+0+0
no_focus [class="^Quiet\$"]
EOT
use File::Temp qw(tempfile);
use JSON::XS;
use X11::XCB qw(PROP_MODE_REPLACE);

# Writes a layout node with its keys in the order i3-save-tree uses: "type"
# first and the child lists last.
my $json_value = JSON::XS->new->allow_nonref;
sub layout_json {
    my ($value) = @_;
    return '[' . join(', ', map { layout_json($_) } @$value) . ']' if ref($value) eq 'ARRAY';
    return $json_value->encode($value) if ref($value) ne 'HASH';
    my $rank = sub { $_[0] eq 'type' ? 0 : ($_[0] =~ /nodes$/ ? 2 : 1) };
    my @keys = sort { $rank->($a) <=> $rank->($b) || $a cmp $b } keys %$value;
    return '{' . join(', ', map { $json_value->encode($_) . ': ' . layout_json($value->{$_}) } @keys) . '}';
}

sub append_layout {
    my (@nodes) = @_;
    my ($fh, $filename) = tempfile(UNLINK => 1);
    print $fh join("\n", map { layout_json($_) } @nodes);
    close($fh);
    my $reply = cmd "append_layout $filename";
    ok($reply->[0]->{success}, 'append_layout succeeded');
}

sub slot {
    my ($name, $class) = @_;
    return { type => 'con', name => $name, swallows => [ { class => "^$class\$" } ] };
}

sub leaves {
    my ($con) = @_;
    my @nodes = (@{$con->{nodes}}, @{$con->{floating_nodes}});
    return ($con) if $con->{type} eq 'con' && !@nodes;
    return map { leaves($_) } @nodes;
}

sub find_con {
    my ($con, $name) = @_;
    return $con if ($con->{name} // '') eq $name;
    for my $child (@{$con->{nodes}}, @{$con->{floating_nodes}}) {
        my $found = find_con($child, $name);
        return $found if $found;
    }
    return undef;
}

sub find_layout {
    my ($con, $layout) = @_;
    return $con if $con->{type} eq 'con' && $con->{layout} eq $layout;
    for my $child (@{$con->{nodes}}) {
        my $found = find_layout($child, $layout);
        return $found if $found;
    }
    return undef;
}

# The id of the container that i3 reports as focused.
sub focused_id {
    my ($con) = @_;
    $con //= i3(get_socket_path())->get_tree->recv;
    return $con->{id} if $con->{focused};
    for my $child (@{$con->{nodes}}, @{$con->{floating_nodes}}) {
        my $found = focused_id($child);
        return $found if defined($found);
    }
    return undef;
}

sub synced_warp_pointer {
    my ($x_px, $y_px) = @_;
    sync_with_i3;
    $x->root->warp_pointer($x_px, $y_px);
    sync_with_i3;
}

sub program {
    my ($title, $class) = @_;
    return open_window(name => $title, before_map => sub {
        my ($window) = @_;
        my $value = "$class\0$class\0";
        $x->change_property(PROP_MODE_REPLACE, $window->id,
                            $x->atom(name => 'WM_CLASS')->id,
                            $x->atom(name => 'STRING')->id, 8, length($value), $value);
    });
}

# Opens a Quiet window and checks that it filled the container named $name
# without taking focus or sending a focus event.
sub fill_quietly {
    my ($ws, $name, $description) = @_;
    my $window;
    my @events = events_for(sub { $window = program('Q', 'Quiet') }, 'window');
    sync_with_i3;
    my $con = find_con(get_ws($ws), 'Q');
    ok(defined($con) && $con->{window} == $window->id, "$description: the window filled its container");
    my @focus = grep { $_->{change} eq 'focus' && $_->{container}->{window} == $window->id } @events;
    is(scalar @focus, 0, "$description: no focus event for the window");
    isnt($x->input_focus, $window->id, "$description: X input focus is not on the window");
    isnt(focused_id(), $con->{id},"$description: the focused container is elsewhere");
    is(focused_ws(), $ws, "$description: focus stays on the workspace");
    return ($window, $con);
}

################################################################################
# A focus command aimed at the placeholder's container.
################################################################################

my $ws = fresh_workspace;
synced_warp_pointer(750, 500);
append_layout({ type => 'con', layout => 'splith', nodes => [ slot('quiet', 'Quiet'), slot('loud', 'Loud') ] });
my $quiet = find_con(get_ws($ws), 'quiet');
cmd "[con_id=$quiet->{id}] focus";
is(focused_id(), $quiet->{id}, 'the placeholder container is focused by command');
fill_quietly($ws, 'quiet', 'focus command');

################################################################################
# The pointer slid onto the placeholder with focus_follows_mouse.
################################################################################

$ws = fresh_workspace;
synced_warp_pointer(750, 500);
append_layout({ type => 'con', layout => 'splith', nodes => [ slot('quiet', 'Quiet'), slot('loud', 'Loud') ] });
synced_warp_pointer(250, 500);
$quiet = find_con(get_ws($ws), 'quiet');
is(focused_id(), $quiet->{id}, 'the placeholder container is focused by the pointer');
my ($window, $con) = fill_quietly($ws, 'quiet', 'pointer');

# Later pointer movement focuses the window normally again.
synced_warp_pointer(750, 500);
isnt($x->input_focus, $window->id, 'the pointer moved off the window');
synced_warp_pointer(250, 500);
is($x->input_focus, $window->id, 'sliding back onto the window focuses it');

################################################################################
# The first window exemption: a lone placeholder still takes focus.
################################################################################

$ws = fresh_workspace;
append_layout(slot('lone', 'Quiet'));
$window = program('Q', 'Quiet');
is($x->input_focus, $window->id, 'a no_focus window filling the only placeholder is focused');

################################################################################
# Tabbed and stacked parents keep the filled container as the visible child.
################################################################################

$ws = fresh_workspace;
synced_warp_pointer(750, 500);
append_layout({ type => 'con', layout => 'splith', nodes => [
    { type => 'con', layout => 'tabbed', nodes => [ slot('tab-loud', 'Loud'), slot('tab-quiet', 'Quiet') ] },
    slot('side', 'Side'),
] });
cmd '[con_id=' . find_con(get_ws($ws), 'tab-quiet')->{id} . '] focus';
($window, $con) = fill_quietly($ws, 'tab-quiet', 'tabbed');
my $tabbed = find_layout(get_ws($ws), 'tabbed');
ok(defined($tabbed), 'the tabbed parent exists');
is($tabbed->{focus}->[0], $con->{id}, 'the filled tab stays the visible tab');
synced_warp_pointer(250, 500);
is($x->input_focus, $window->id, 'sliding onto the filled tab focuses it');

# The tabbed container alone on its workspace, focused through a mark.
$ws = fresh_workspace;
append_layout({ type => 'con', layout => 'tabbed', nodes => [ slot('alone-loud', 'Loud'), slot('alone-quiet', 'Quiet') ] });
cmd '[con_id=' . find_con(get_ws($ws), 'alone-quiet')->{id} . '] mark quiet-slot';
cmd '[con_mark=quiet-slot] focus';
($window, $con) = fill_quietly($ws, 'alone-quiet', 'tabbed alone');
$tabbed = find_layout(get_ws($ws), 'tabbed');
is($tabbed->{focus}->[0], $con->{id}, 'the filled tab of a lone tabbed container stays visible');

$ws = fresh_workspace;
synced_warp_pointer(750, 500);
append_layout({ type => 'con', layout => 'splith', nodes => [
    { type => 'con', layout => 'tabbed', nodes => [
        slot('outer-loud', 'Loud'),
        { type => 'con', layout => 'stacked', nodes => [ slot('stack-loud', 'Loud'), slot('stack-quiet', 'Quiet') ] },
    ] },
    slot('side', 'Side'),
] });
cmd '[con_id=' . find_con(get_ws($ws), 'stack-quiet')->{id} . '] focus';
($window, $con) = fill_quietly($ws, 'stack-quiet', 'stacked in tabbed');
$tabbed = find_layout(get_ws($ws), 'tabbed');
my $stacked = find_layout($tabbed, 'stacked');
ok(defined($tabbed) && defined($stacked), 'the tabbed and stacked parents exist');
is($tabbed->{focus}->[0], $stacked->{id}, 'the tabbed parent still shows the stacked child');
is($stacked->{focus}->[0], $con->{id}, 'the stacked parent still shows the filled container');

done_testing;
