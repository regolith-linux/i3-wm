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
# • http://onyxneon.com/books/modern_perl/modern_perl_a4.pdf
#   (unless you are already familiar with Perl)
#
# Tests how i3 finds the parent of a new window: WM_TRANSIENT_FOR is
# followed through windows which are not managed (loop-safe), and only then a
# managed WM_CLIENT_LEADER is used. The window opens on the parent's workspace.
# Also covers the scenario that was skipped in t/114-client-leader.t.
# Ticket: #4242
use i3test i3_autostart => 0;

sub i3_config {
    return "# i3 config file (v4)\n" .
        "font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1\n" .
        join("\n", @_) . "\n";
}

sub select_ws {
    my ($name) = @_;
    my $reply = cmd qq{workspace "$name"};
    ok($reply->[0]{success}, "selected workspace $name");
}

sub node_for {
    my ($node, $window) = @_;
    return unless $node;
    return $node if ($node->{window} // 0) == $window->id;
    for my $child (@{$node->{nodes}}, @{$node->{floating_nodes}}) {
        my $found = node_for($child, $window);
        return $found if $found;
    }
    return;
}

sub check_placement {
    my ($window, $ws, $message) = @_;
    my $node = node_for(get_ws($ws), $window);
    ok($node, $message) or diag('expected window ' . $window->id . " on $ws");
    return $node;
}

# Creates (but does not map) a window with the given WM_TRANSIENT_FOR and
# WM_CLIENT_LEADER windows.
sub new_dialog {
    my ($parent, $leader, %args) = @_;
    my $window = open_window(dont_map => 1, %args);
    $window->transient_for($parent) if defined $parent;
    $window->client_leader($leader) if defined $leader;
    return $window;
}

# Maps the window and waits until i3 has processed the map request. The
# window may land on a workspace which is not visible, so wait_for_map()
# cannot be used.
sub map_dialog {
    my ($window) = @_;
    $window->map;
    return sync_with_i3;
}

sub hint32 {
    my ($window, $name, $type, $value) = @_;
    $x->change_property(0, $window->id, $x->atom(name => $name)->id,
        $x->atom(name => $type)->id, 32, 1, pack('L', $value));
}

{
    my $pid = launch_with_config(i3_config());

    my $owner_ws = fresh_workspace;
    my $owner = open_window;
    my $hop = new_dialog($owner, undef);
    my $second_hop = new_dialog($hop, undef);

    my $leader_ws = fresh_workspace;
    my $leader = open_window;
    my $here = fresh_workspace;
    open_window;

    for my $test (
        [$owner, undef, $owner_ws, 'direct transient parent'],
        [$hop, undef, $owner_ws, 'one unmanaged hop'],
        [$second_hop, undef, $owner_ws, 'two unmanaged hops'],
        [$second_hop, $leader, $owner_ws, 'transient walk outranks managed leader'],
        [undef, $leader, $leader_ws, 'managed leader without a transient hint'],
        [undef, $hop, $here, 'unmanaged leader is not walked'],
        [undef, $second_hop, $here, 'unmanaged leader does not yield a parent'],
    ) {
        my ($parent, $client_leader, $expected, $name) = @$test;
        my $dialog = new_dialog($parent, $client_leader);
        map_dialog($dialog);
        check_placement($dialog, $expected, $name);
    }

    # Construct the raw properties for topology that a convenience setter may
    # normalize. The sync itself has a four-second deadline.
    my $root_hop = new_dialog(undef, undef);
    hint32($root_hop, 'WM_TRANSIENT_FOR', 'WINDOW', $x->get_root_window);
    my $dead_end = new_dialog(undef, undef);
    my $a = new_dialog(undef, undef);
    my $b = new_dialog($a, undef);
    $a->transient_for($b);
    my $self = new_dialog(undef, undef);
    hint32($self, 'WM_TRANSIENT_FOR', 'WINDOW', $self->id);
    my $back = new_dialog(undef, undef);
    my $back_child = new_dialog($back, undef);
    $back->transient_for($back_child);
    my $self_leader = new_dialog(undef, undef);
    hint32($self_leader, 'WM_CLIENT_LEADER', 'WINDOW', $self_leader->id);

    for my $test (
        [$self, $here, 'self-reference'],
        [$back_child, $here, 'hop back to the new client'],
        [new_dialog($a, undef), $here, 'mutual loop in unmanaged windows'],
        [new_dialog($root_hop, undef), $here, 'chain ends at the root'],
        [new_dialog($dead_end, undef), $here, 'chain ends at a missing hint'],
        [$self_leader, $here, 'self as the client leader'],
        [new_dialog($a, $leader), $leader_ws, 'loop falls back to managed leader'],
        [new_dialog($root_hop, $leader), $leader_ws, 'root termination falls back to leader'],
        [new_dialog($dead_end, $leader), $leader_ws, 'missing hint falls back to leader'],
    ) {
        my ($dialog, $expected, $name) = @$test;
        unless (ok(map_dialog($dialog), "$name completes within the sync timeout")) {
            exit_forcefully($pid, 'KILL');
            done_testing;
            exit;
        }
        check_placement($dialog, $expected, $name);
    }

    # Give the leader its own transient owner, then move the leader away.
    select_ws($owner_ws);
    my $transient_leader = new_dialog($owner, undef);
    map_dialog($transient_leader);
    my $reply = cmd '[id=' . $transient_leader->id . qq{] move container to workspace "$leader_ws"};
    ok($reply->[0]{success}, 'moved transient leader away from its own parent');
    check_placement($transient_leader, $leader_ws, 'leader is managed on a different workspace than its own parent');
    select_ws($here);
    my $dialog = new_dialog(undef, $transient_leader);
    map_dialog($dialog);
    check_placement($dialog, $leader_ws, 'managed leader is used directly');
    kill_all_windows;
    exit_gracefully($pid);
}

{
    my $pid = launch_with_config(i3_config());

    # The disabled placement scenario from 114-client-leader.t.
    my $destination = fresh_workspace;
    my $parent = open_window(name => 'Parent window');

    my $origin = fresh_workspace;
    my $anchor = open_window;
    my $child = new_dialog(undef, $parent, name => 'Child window');
    ok(map_dialog($child), 'i3 processed the child map request');
    check_placement($child, $destination, 'leader puts the child on the hidden workspace');
    is($x->input_focus, $anchor->id, 'child did not steal keyboard focus');
    is(focused_ws(), $origin, 'the other workspace remains focused');

    select_ws($destination);
    is($x->input_focus, $child->id, 'child receives focus on return to its workspace');
    kill_all_windows;
    exit_gracefully($pid);
}

done_testing;
