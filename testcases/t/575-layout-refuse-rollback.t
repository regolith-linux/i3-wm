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
# A refused layout file leaves no part of itself behind: the tree, workspace
# and marks replies are unchanged, X input focus stays, no placeholder window
# is created, no window or workspace event is sent, the focused empty
# workspace keeps its id, back_and_forth keeps its destination and workspace
# names in the refused file spend no numeric suffix.
# Ticket: #4352
use i3test;
use File::Temp qw(tempfile);
use JSON::XS;

my $json = JSON::XS->new->canonical;

sub root_children {
    my $cookie = $x->query_tree($x->get_root_window());
    return $x->query_tree_reply($cookie->{sequence})->{children_len};
}

sub observed {
    my $i3 = i3(get_socket_path());
    return {
        tree => $json->encode($i3->get_tree->recv),
        workspaces => $json->encode($i3->get_workspaces->recv),
        marks => $json->encode($i3->get_marks->recv),
        focus => $x->input_focus,
        windows => root_children(),
    };
}

sub write_file {
    my ($text) = @_;
    my ($fh, $filename) = tempfile(UNLINK => 1);
    print $fh $text;
    close($fh);
    return $filename;
}

sub refused {
    my ($text, $description) = @_;
    my $filename = write_file($text);
    my $before = observed();
    my $reply;
    my @workspace_events;
    my @window_events = events_for(
        sub { $reply = cmd "append_layout $filename" },
        'window', { workspace => sub { push @workspace_events, shift } });
    ok(!$reply->[0]->{success}, "refused: $description");
    is_deeply(observed(), $before, "nothing observable changed: $description");
    is(scalar @window_events, 0, "no window event: $description");
    is(scalar @workspace_events, 0, "no workspace event: $description");
}

my $slot = '{"type": "con", "name": "s", "swallows": [{"class": "^s$"}]}';
my $broken = '{"type": "con", "swallows": [{}]}';

fresh_workspace;
my $urgent = open_window(name => 'Urgent');
fresh_workspace;
open_window(name => 'Other');
$urgent->add_hint('urgency');
sync_with_i3;

cmd 'workspace roll-a';
open_window(name => 'Marked');
cmd 'mark keep';

my $reply = cmd 'append_layout ' . write_file(qq({"type": "workspace", "name": "roll-taken", "nodes": [$slot]}));
ok($reply->[0]->{success}, 'a good workspace node takes the name roll-taken');

cmd 'workspace roll-b';
is(focused_ws(), 'roll-b', 'the empty workspace roll-b is focused');
my $empty_id = get_ws('roll-b')->{id};

refused(qq({"type": "workspace", "name": "roll-taken", "nodes": [$slot]}\n) .
        qq({"type": "workspace", "name": "roll-a", "nodes": [{"type": "con", "focused": true, "marks": ["stolen"], "swallows": [{"class": "^s\$"}]}]}\n) .
        qq({"type": "workspace", "name": "roll-c", "nodes": [$broken]}),
        'workspace nodes naming taken and previous workspaces, broken third node');

refused(qq({"type": "con", "layout": "splith", "nodes": [$slot, {"type": "con", "focused": true, "marks": ["keep"], "nodes": [$slot,
          {"type": "con", "layout": "stacked", "nodes": [$slot, $broken]}]}]}),
        'marks and focus flags before a deeply buried broken entry');

refused(qq($slot\n{"type": "floating_con", "focused": true, "nodes": [$slot]}\n{"type": "con", "nodes": 1}),
        'broken trailing top-level value after a floating container');

refused(qq({"type": "con", "urgent": true, "nodes": [{"type": "workspace", "name": "roll-d"}]}),
        'workspace node inside a con');

is(get_ws('roll-b')->{id}, $empty_id, 'the focused empty workspace keeps its id');
is_deeply(get_ws('roll-b')->{nodes}, [], 'the focused empty workspace is still empty');

$reply = cmd 'append_layout ' . write_file(qq({"type": "workspace", "name": "roll-taken", "nodes": [$slot]}));
ok($reply->[0]->{success}, 'a good file reusing the taken name is accepted');
ok(grep({ $_ eq 'roll-taken_1' } @{get_workspace_names()}), 'it earns the first suffix');
ok(!grep({ $_ eq 'roll-taken_2' } @{get_workspace_names()}), 'no suffix was spent by the refused file');

cmd 'workspace back_and_forth';
is(focused_ws(), 'roll-a', 'back_and_forth still goes to the previous workspace');

does_i3_live;

done_testing;
