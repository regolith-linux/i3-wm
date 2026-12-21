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
# Real windows that fit several waiting containers still fill the first one in
# tree order: nested tiling containers before later siblings, tiling before
# floating, and workspaces in the order the tree lists them.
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

# Leaves in i3's matching order: tiling children first, then floating ones.
sub leaves {
    my ($con) = @_;
    my @nodes = (@{$con->{nodes}}, @{$con->{floating_nodes}});
    return ($con) if $con->{type} eq 'con' && !@nodes;
    return map { leaves($_) } @nodes;
}

sub program {
    my ($title, $class, %args) = @_;
    my %open = (name => $title, before_map => sub {
        my ($window) = @_;
        my $value = "$class\0$class\0";
        $x->change_property(PROP_MODE_REPLACE, $window->id,
                            $x->atom(name => 'WM_CLASS')->id,
                            $x->atom(name => 'STRING')->id, 8, length($value), $value);
    });
    return open_window(%open) unless $args{hidden};
    my $window = open_window(%open, dont_map => 1);
    $window->map;
    sync_with_i3;
    return $window;
}

################################################################################
# One workspace: floating containers come after all tiling ones.
################################################################################

my $ws = fresh_workspace;
append_layout({ type => 'con', layout => 'splith', nodes => [
    { type => 'con', layout => 'splitv', nodes => [ slot('first', { class => '^Same$' }) ] },
    slot('second', { title => '^Second$' }, { class => '^Same$' }),
] }, { type => 'floating_con', nodes => [ slot('third', { class => '^Same$' }) ] });

my @windows = map { program("w$_", 'Same') } 1 .. 3;
my @leaves = leaves(get_ws($ws));
is_deeply([ map { $_->{window} } @leaves ], [ map { $_->id } @windows ],
          'the windows fill the containers in tree order, floating last');
my $extra = program('w4', 'Same');
@leaves = leaves(get_ws($ws));
is(scalar @leaves, 4, 'one more window opens in a new container');
is_deeply([ sort map { $_->{window} } @leaves ], [ sort map { $_->id } @windows, $extra ],
          'the filled containers keep their windows');
is(scalar(grep { @{$_->{swallows} // []} } @leaves), 0, 'no container is left waiting');

# A window whose title fits a later container but whose class fits an earlier
# one goes to the earlier container.
$ws = fresh_workspace;
append_layout({ type => 'con', layout => 'tabbed', nodes => [
    slot('by-class', { class => '^Both$' }),
    slot('by-title', { title => '^Both$' }),
] });
my $both = program('Both', 'Both');
my $title_only = program('Both', 'Other');
@leaves = leaves(get_ws($ws));
is_deeply([ map { $_->{window} } @leaves ], [ $both->id, $title_only->id ],
          'the first fitting container wins, the next window takes the other');

################################################################################
# Several workspaces: the tree order of the workspaces decides.
################################################################################

my $visible = fresh_workspace;
append_layout(
    { type => 'workspace', name => 'order-one', nodes => [ slot('one', { class => '^Many$' }) ] },
    { type => 'workspace', name => 'order-two', nodes => [ slot('two', { class => '^Many$' }) ] },
);
my @content = map { @{$_->{nodes}} } grep { $_->{type} eq 'con' && $_->{name} eq 'content' }
              map { @{$_->{nodes}} } grep { $_->{name} !~ /^__/ }
              @{i3(get_socket_path())->get_tree->recv->{nodes}};
my @order = map { $_->{name} } grep { $_->{name} =~ /^order-/ } @content;
is(scalar @order, 2, 'both workspaces are in the tree');

my $one = program('m1', 'Many', hidden => 1);
my $two = program('m2', 'Many', hidden => 1);
is((leaves(get_ws($order[0])))[0]->{window}, $one->id, 'the first window fills the workspace listed first');
is((leaves(get_ws($order[1])))[0]->{window}, $two->id, 'the second window fills the next one');

done_testing;
