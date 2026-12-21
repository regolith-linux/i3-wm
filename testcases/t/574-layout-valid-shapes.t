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
# The layout file shapes that append_layout accepted before the stricter checks
# are still accepted and still build the same nodes: lone and several workspace
# nodes, nameless and taken workspace names, bare workspace nodes, outermost
# arrays, upper-case types, --workspace dumps and workspace nodes with floating
# children.
use i3test;
use File::Temp qw(tempfile);

sub append_text {
    my ($text, $description) = @_;
    my ($fh, $filename) = tempfile(UNLINK => 1);
    print $fh $text;
    close($fh);
    my $reply = cmd "append_layout $filename";
    ok($reply->[0]->{success}, "accepted: $description");
}

sub leaves {
    my ($con) = @_;
    my @nodes = (@{$con->{nodes}}, @{$con->{floating_nodes}});
    return ($con) if $con->{type} eq 'con' && !@nodes;
    return map { leaves($_) } @nodes;
}

sub leaf_names {
    my ($ws) = @_;
    my @leaves = leaves(get_ws($ws));
    ok(defined($_->{window}), "$_->{name} on $ws waits with a placeholder") for @leaves;
    return [ map { $_->{name} } @leaves ];
}

sub slot {
    my ($name) = @_;
    return qq({"type": "con", "name": "$name", "swallows": [{"class": "^$name\$"}]});
}

my $start = fresh_workspace;
open_window(name => 'Witness');

append_text(qq({"type": "workspace", "name": "shape-one", "layout": "splitv", "nodes": [${\ slot('a')}, ${\ slot('b')}]}),
            'lone workspace node');
is(get_ws('shape-one')->{layout}, 'splitv', 'the workspace layout is restored');
is_deeply(leaf_names('shape-one'), [ qw(a b) ], 'the workspace holds its containers');
is(focused_ws(), $start, 'focus stays on the current workspace');

append_text(qq({"type": "workspace", "name": "shape-two", "nodes": [${\ slot('c')}]}\n) .
            qq({"type": "workspace", "name": "shape-three", "nodes": [${\ slot('d')}]}),
            'several workspace nodes');
is_deeply(leaf_names('shape-two'), [ 'c' ], 'first of several workspace nodes');
is_deeply(leaf_names('shape-three'), [ 'd' ], 'second of several workspace nodes');

append_text(qq({"type": "workspace", "nodes": [${\ slot('e')}]}), 'nameless workspace node');
is_deeply(leaf_names('unnamed'), [ 'e' ], 'a nameless workspace is called unnamed');
append_text(qq({"type": "workspace", "name": "", "nodes": [${\ slot('f')}]}), 'empty workspace name');
is_deeply(leaf_names('unnamed_1'), [ 'f' ], 'a second nameless workspace gets a suffix');

append_text(qq({"type": "workspace", "name": "shape-one", "nodes": [${\ slot('g')}]}), 'taken workspace name');
is_deeply(leaf_names('shape-one_1'), [ 'g' ], 'a taken name gets the first suffix');
is_deeply(leaf_names('shape-one'), [ qw(a b) ], 'the original workspace is untouched');

append_text('{"type": "workspace", "name": "shape-bare"}', 'bare workspace node');
ok(grep({ $_ eq 'shape-bare' } @{get_workspace_names()}), 'the bare workspace exists');

append_text(qq({"type": "WORKSPACE", "name": "shape-upper", "nodes": [{"type": "Con", "name": "h", "swallows": [{"class": "^h\$"}]}]}),
            'upper-case types');
is_deeply(leaf_names('shape-upper'), [ 'h' ], 'upper-case types still build nodes');

append_text(qq([{"type": "workspace", "name": "shape-array", "nodes": [${\ slot('i')}]}]), 'outermost array of workspaces');
is_deeply(leaf_names('shape-array'), [ 'i' ], 'an outermost array of workspace nodes');

append_text(qq({"type": "workspace", "name": "shape-float", "floating_nodes": [{"type": "floating_con", "nodes": [${\ slot('j')}]}]}),
            'workspace node with a floating child');
is(scalar @{get_ws('shape-float')->{floating_nodes}}, 1, 'the floating child is restored as floating');
is_deeply(leaf_names('shape-float'), [ 'j' ], 'the floating child holds its container');

# --workspace dumps: plain con and floating_con nodes onto the current workspace.
my $dump = fresh_workspace;
append_text(qq(${\ slot('k')}\n{"type": "floating_con", "nodes": [${\ slot('l')}]}), 'workspace dump');
my $ws = get_ws($dump);
is(scalar @{$ws->{nodes}}, 1, 'one tiling container');
is(scalar @{$ws->{floating_nodes}}, 1, 'one floating container');
is_deeply(leaf_names($dump), [ qw(k l) ], 'the dump holds its containers');

my $array = fresh_workspace;
append_text(qq([{"type": "con", "layout": "tabbed", "nodes": [${\ slot('m')}, ${\ slot('n')}]}, ${\ slot('o')}]),
            'outermost array of cons');
$ws = get_ws($array);
is($ws->{nodes}->[0]->{layout}, 'tabbed', 'nested layouts are restored');
is_deeply(leaf_names($array), [ qw(m n o) ], 'the array holds its containers');

done_testing;
