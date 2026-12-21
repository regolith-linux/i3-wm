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
# A placeholder window of a restored layout can only be taken by the container
# it was opened for: no other container's swallow criteria may claim it, at any
# depth, across tabbed/stacked parents, floating containers and separate
# append_layout calls. Real windows still fill the first matching container in
# tree order.
# Ticket: #4389, #4185, #2414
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

sub slot {
    my ($name, @criteria) = @_;
    return { type => 'con', name => $name, swallows => \@criteria };
}

sub leaves {
    my ($con) = @_;
    my @nodes = (@{$con->{nodes}}, @{$con->{floating_nodes}});
    return ($con) if $con->{type} eq 'con' && !@nodes;
    return map { leaves($_) } @nodes;
}

# Every waiting container has its own placeholder, its name and exactly its
# criteria from the file.
sub check_waiting {
    my ($ws, @slots) = @_;
    my @leaves = leaves(get_ws($ws));
    is(scalar @leaves, scalar @slots, 'one leaf per container of the file');
    for my $i (0 .. $#slots) {
        my $name = $slots[$i]->{name};
        ok(defined($leaves[$i]->{window}), "$name has a placeholder window");
        is($leaves[$i]->{name}, $name, "$name keeps its name");
        is_deeply($leaves[$i]->{swallows}, $slots[$i]->{swallows},
                  "$name keeps exactly its swallow criteria");
    }
}

sub check_filled {
    my ($ws, @windows) = @_;
    my @leaves = leaves(get_ws($ws));
    is_deeply([ map { $_->{window} } @leaves ], [ map { $_->id } @windows ],
              'the windows fill the intended containers, no extra containers');
}

sub program {
    my ($title, $class, $instance, %args) = @_;
    $instance //= $class;
    my %open = (name => $title);
    if (defined($class)) {
        $open{before_map} = sub {
            my ($window) = @_;
            my $value = "$instance\0$class\0";
            $x->change_property(PROP_MODE_REPLACE, $window->id,
                                $x->atom(name => 'WM_CLASS')->id,
                                $x->atom(name => 'STRING')->id, 8, length($value), $value);
        };
    }
    return open_window(%open) unless $args{hidden};
    # i3 does not map windows on a workspace that is not shown.
    my $window = open_window(%open, dont_map => 1);
    $window->map;
    sync_with_i3;
    return $window;
}

################################################################################
# Titles that fit another container's placeholder caption, inside a nested
# split, tabbed or stacked parent.
################################################################################

for my $layout (qw(splitv tabbed stacked)) {
    my $ws = fresh_workspace;
    my $first = slot('Draft', { title => '^Review$' }, { class => '^Editor$' });
    my $second = slot('Review', { title => '^Draft$' });
    my $third = slot('Console', { title => '^Draft$' }, { instance => '^shell$' });
    append_layout({ type => 'con', layout => 'splith', nodes => [
        { type => 'con', layout => $layout, nodes => [ $first, $second ] },
        $third,
    ] });
    check_waiting($ws, $first, $second, $third);

    my $right = program('Draft', 'Reader');
    # A real window without WM_CLASS must still be taken by a title rule.
    my $left = program('Review');
    my $console = program('Terminal', 'Terminal', 'shell');
    check_filled($ws, $left, $right, $console);
}

################################################################################
# Criteria that match empty values (class=".*", title=".").
################################################################################

for my $criteria ({ class => '.*' }, { title => '.' }) {
    my $ws = fresh_workspace;
    my $head = slot('Queue head', $criteria);
    my $tail = slot('Queue tail', $criteria);
    append_layout($head, $tail);
    check_waiting($ws, $head, $tail);

    my $older = program('First document', 'Writer');
    my $newer = program('Second document', 'Writer');
    check_filled($ws, $older, $newer);
}

################################################################################
# A tiling container cannot claim a floating container's placeholder.
################################################################################

{
    my $ws = fresh_workspace;
    my $tile = slot('Canvas', { title => '^Palette$' });
    my $float = slot('Palette', { title => '^Color tools$' });
    append_layout($tile, { type => 'floating_con', layout => 'splith',
                           rect => { x => 35, y => 70, width => 210, height => 130 },
                           nodes => [ $float ] });
    check_waiting($ws, $tile, $float);

    my $canvas = program('Palette', 'Paint');
    my $palette = program('Color tools', 'Paint');
    check_filled($ws, $canvas, $palette);
    is(get_ws($ws)->{floating_nodes}->[0]->{nodes}->[0]->{window}, $palette->id,
       'the palette is in the floating container');
}

################################################################################
# Separate append_layout calls on different workspaces.
################################################################################

{
    my $ws_a = fresh_workspace;
    my $source = slot('Source', { title => '^Preview$' });
    append_layout($source);
    my $ws_b = fresh_workspace;
    my $preview = slot('Preview', { title => '^Rendered$' });
    append_layout($preview);
    check_waiting($ws_a, $source);
    check_waiting($ws_b, $preview);

    my $rendered = program('Rendered', 'Viewer');
    my $compiler = program('Preview', 'Compiler', undef, hidden => 1);
    check_filled($ws_a, $compiler);
    check_filled($ws_b, $rendered);
}

done_testing;
