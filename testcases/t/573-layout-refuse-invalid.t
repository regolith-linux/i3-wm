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
# append_layout refuses layout files that cannot describe a sane tree: unknown
# node types, misplaced workspace and floating nodes, unusable swallow entries,
# regular expressions that do not compile and nodes/floating_nodes/swallows
# values that are not lists. The reply is a failure with an error message, the
# tree stays as it was and i3 keeps answering.
# Ticket: #4352, #5884
use i3test;
use File::Temp qw(tempfile);
use JSON::XS;

my $json = JSON::XS->new->canonical;

sub tree_text {
    return $json->encode(i3(get_socket_path())->get_tree->recv);
}

sub refused {
    my ($text, $description) = @_;
    my ($fh, $filename) = tempfile(UNLINK => 1);
    print $fh $text;
    close($fh);
    my $before = tree_text();
    my $reply = cmd "append_layout $filename";
    ok(!$reply->[0]->{success}, "refused: $description");
    ok(defined($reply->[0]->{error}) && length($reply->[0]->{error}),
       "error message set: $description");
    is(tree_text(), $before, "tree unchanged: $description");
    ok(ref(get_workspace_names()) eq 'ARRAY', "workspace list answers: $description");
}

my $slot = '{"type": "con", "name": "s", "swallows": [{"class": "^s$"}]}';
my $floating = qq({"type": "floating_con", "nodes": [$slot]});

fresh_workspace;
open_window(name => 'Witness');

################################################################################
# Node types.
################################################################################

for my $type ('"output"', '"root"', '"dockarea"', '"foo"', '""','"w"', '"con "', '1', '0', 'true', 'null') {
    refused(qq({"type": $type, "swallows": [{"class": "^s\$"}]}), "type $type");
}
refused(qq({"type": "con", "nodes": [{"type": "flo", "nodes": [$slot]}]}),
        'unknown type of a nested node');

################################################################################
# Workspace nodes and floating nodes in the wrong place.
################################################################################

refused(qq({"type": "con", "nodes": [{"type": "workspace", "name": "inner"}]}),
        'workspace node inside a con');
refused(qq({"type": "workspace", "name": "outer", "nodes": [{"type": "workspace", "name": "inner"}]}),
        'workspace node inside a workspace');
refused(qq({"type": "workspace", "name": "mixed"}\n$slot), 'workspace node, then a con');
refused(qq($slot\n{"type": "workspace", "name": "mixed"}), 'con, then a workspace node');
refused(qq($floating\n{"type": "workspace", "name": "mixed"}), 'floating_con, then a workspace node');
refused(qq([{"type": "workspace", "name": "mixed"}, $slot]), 'mixed outermost array');
refused(qq({"type": "con", "name": "bad", "floating_nodes": [$floating]}),
        'floating_nodes on a con');
refused(qq({"type": "con", "nodes": [{"type": "con", "floating_nodes": [$floating]}]}),
        'floating_nodes on a nested con');
refused(qq({"type": "con", "nodes": [$floating]}), 'floating_con inside a con');
refused(qq({"type": "workspace", "name": "fc", "nodes": [$floating]}),
        'floating_con in the nodes of a workspace');
refused(qq({"type": "workspace", "name": "fc", "floating_nodes": [{"type": "floating_con", "nodes": [$floating]}]}),
        'floating_con inside a floating_con');

################################################################################
# Swallow entries.
################################################################################

refused('{"type": "con", "swallows": [{}]}', 'empty swallow entry');
refused('{"type": "con", "swallows": [{"colour": "^s$"}]}', 'swallow entry with an unknown key');
refused('{"type": "con", "swallows": [{"class": "^s$"}, {}]}', 'empty entry after a good one');
for my $key (qw(class instance window_role title machine)) {
    refused(qq|{"type": "con", "swallows": [{"$key": "(unclosed"}]}|, "bad regular expression in $key");
}

################################################################################
# Values that are not lists.
################################################################################

for my $value ('true', 'false', 'null', '1', '"s"', '{}') {
    refused(qq({"type": "con", "nodes": $value}), "nodes is $value");
    refused(qq({"type": "workspace", "name": "nl", "nodes": $value}), "nodes of a workspace is $value");
    refused(qq({"type": "workspace", "name": "nl", "floating_nodes": $value}), "floating_nodes is $value");
    refused(qq({"type": "con", "swallows": $value}), "swallows is $value");
}

################################################################################
# Where the broken piece sits makes no difference.
################################################################################

refused(qq({"type": "con", "layout": "splith", "nodes": [$slot, {"type": "con", "nodes": [$slot,
          {"type": "con", "layout": "tabbed", "nodes": [$slot, {"type": "con", "swallows": [{}]}]}]}]}),
        'broken swallow entry several containers deep, behind sound siblings');
refused(qq($slot\n$slot\n{"type": "con", "nodes": [{"type": "nope"}]}), 'broken trailing top-level value');
refused(qq({"type": "workspace", "name": "first", "nodes": [$slot]}\n{"type": "workspace", "name": "second", "nodes": [{"type": "con", "swallows": [{"class": "["}]}]}),
        'broken second workspace node');

does_i3_live;

done_testing;
