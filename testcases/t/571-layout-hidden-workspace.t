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
# When append_layout restores a workspace node that is not shown, every waiting
# container gets its placeholder window right away. Once the workspace is shown,
# each placeholder is mapped with the size of its container. Filling such a
# container later leaves no empty swallow entries behind.
# Ticket: #4352
use i3test;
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

sub leaves {
    my ($con) = @_;
    my @nodes = (@{$con->{nodes}}, @{$con->{floating_nodes}});
    return ($con) if $con->{type} eq 'con' && !@nodes;
    return map { leaves($_) } @nodes;
}

sub program {
    my ($title, $class) = @_;
    my $window = open_window(name => $title, dont_map => 1, before_map => sub {
        my ($window) = @_;
        my $value = "$class\0$class\0";
        $x->change_property(PROP_MODE_REPLACE, $window->id,
                            $x->atom(name => 'WM_CLASS')->id,
                            $x->atom(name => 'STRING')->id, 8, length($value), $value);
    });
    $window->map;
    sync_with_i3;
    return $window;
}

my $visible = fresh_workspace;
open_window(name => 'Bystander');

append_layout({
    type => 'workspace',
    name => 'hidden-layout',
    layout => 'splith',
    nodes => [
        { type => 'con', name => 'left', swallows => [ { class => '^Left$' } ] },
        { type => 'con', layout => 'tabbed', nodes => [
            { type => 'con', name => 'tab-a', swallows => [ { class => '^TabA$' } ] },
            { type => 'con', name => 'tab-b', swallows => [ { class => '^TabB$' } ] },
        ] },
    ],
    floating_nodes => [
        { type => 'floating_con', rect => { x => 40, y => 40, width => 200, height => 120 },
          nodes => [ { type => 'con', name => 'float', swallows => [ { class => '^Float$' } ] } ] },
    ],
});

is(focused_ws(), $visible, 'the restored workspace is not shown');

my @waiting = leaves(get_ws('hidden-layout'));
is_deeply([ map { $_->{name} } @waiting ], [ qw(left tab-a tab-b float) ],
          'all containers were restored');
for my $leaf (@waiting) {
    ok(defined($leaf->{window}), "$leaf->{name} has a placeholder window right after the reply");
}

cmd 'workspace hidden-layout';
sync_with_i3;

my $tree = get_ws('hidden-layout');
my %shown = map { ($_->{name} => $_) } leaves($tree);
# Only the visible tab of the tabbed container is mapped.
my ($tabbed) = grep { $_->{layout} eq 'tabbed' } @{$tree->{nodes}};
my ($visible_tab) = grep { $_->{id} == $tabbed->{focus}->[0] } @{$tabbed->{nodes}};
for my $name ('left', $visible_tab->{name}, 'float') {
    my $leaf = $shown{$name};
    my $attributes = $x->get_window_attributes($leaf->{window});
    my $reply = $x->get_window_attributes_reply($attributes->{sequence});
    is($reply->{map_state}, 2, "the $name placeholder is mapped and viewable");
    my $geometry = $x->get_geometry_reply($x->get_geometry($leaf->{window})->{sequence});
    ok($geometry->{width} > 1 && $geometry->{height} > 1, "the $name placeholder has a real size");
    is($geometry->{width}, $leaf->{window_rect}->{width}, "the $name placeholder is as wide as its container");
    is($geometry->{height}, $leaf->{window_rect}->{height}, "the $name placeholder is as high as its container");
}

# Fill the containers while the workspace is hidden again.
cmd "workspace $visible";
my %windows = (left => program('L', 'Left'), 'tab-b' => program('B', 'TabB'),
               float => program('F', 'Float'));
my %filled = map { ($_->{window} // 0 => $_) } leaves(get_ws('hidden-layout'));
for my $name (sort keys %windows) {
    my $leaf = $filled{$windows{$name}->id};
    ok(defined($leaf), "$name was filled by its window");
    is_deeply($leaf->{swallows}, [], "$name keeps no swallow entries after it was filled");
}
my ($tab_a) = grep { $_->{name} eq 'tab-a' } leaves(get_ws('hidden-layout'));
is_deeply($tab_a->{swallows}, [ { class => '^TabA$' } ], 'the unfilled container keeps its criteria');

done_testing;
