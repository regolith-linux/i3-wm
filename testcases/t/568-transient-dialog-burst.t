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
# Tests several dialogs for one parent on a workspace without focus: each
# one comes first in the focus order, and closing them hands the focus and
# the urgency back as expected.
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

sub workspace_info {
    my ($name) = @_;
    my $ipc = i3(get_socket_path());
    return (grep { $_->{name} eq $name } @{$ipc->get_workspaces->recv})[0];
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

{
    sub wait_for_close {
        my ($ws, $window, $name) = @_;
        for (1 .. 100) {
            sync_with_i3;
            unless (node_for(get_ws($ws), $window)) {
                ok(1, $name);
                return;
            }
        }
        ok(0, $name);
    }

    sub kill_dialog {
        my ($ws, $window, $class, $name) = @_;
        my $reply = cmd qq{[class="^$class\$"] kill};
        ok($reply->[0]{success}, "killed $name by criteria");
        wait_for_close($ws, $window, "$name is gone");
    }

    my $pid = launch_with_config(i3_config(
        'fake-outputs 1024x768+0+0,1024x768+1024+0',
        'workspace Left output fake-0',
        'workspace Right output fake-1',
        'force_display_urgency_hint 0 ms',
    ));

    select_ws('Hide');
    my $parent = open_window;
    select_ws('Right');
    my $right_parent = open_window;
    select_ws('Left');
    my $anchor = open_window;

    # Three dialogs for one hidden parent: each urgent, newest first.
    my @bursts;
    for my $n (1 .. 3) {
        my $dialog = new_dialog($parent, undef, wm_class => "Burst$n");
        map_dialog($dialog);
        push @bursts, $dialog;
    }
    for my $n (1 .. 3) {
        my $node = check_placement($bursts[$n - 1], 'Hide', "burst dialog $n opens on the hidden parent workspace");
        ok($node && $node->{urgent}, "burst dialog $n is urgent");
    }
    ok(get_ws('Hide')->{urgent}, 'hidden workspace is urgent in the tree');
    my $info = workspace_info('Hide');
    ok($info && !$info->{visible} && $info->{urgent}, 'hidden workspace is urgent in get_workspaces');
    is(focused_ws(), 'Left', 'workspace focus stays at the source');
    is($x->input_focus, $anchor->id, 'keyboard focus stays at the source');

    select_ws('Hide');
    sync_with_i3;
    is($x->input_focus, $bursts[2]->id, 'switching focuses the newest dialog');
    my $node = node_for(get_ws('Hide'), $bursts[2]);
    ok($node && !$node->{urgent}, 'focused dialog is no longer urgent');
    ok(workspace_info('Hide')->{urgent}, 'workspace stays urgent while dialogs remain');

    kill_dialog('Hide', $bursts[2], 'Burst3', 'newest dialog');
    is($x->input_focus, $bursts[1]->id, 'focus falls to the next dialog');
    $node = node_for(get_ws('Hide'), $bursts[1]);
    ok($node && !$node->{urgent}, 'newly focused dialog is no longer urgent');
    ok(workspace_info('Hide')->{urgent}, 'workspace stays urgent while one dialog remains');

    kill_dialog('Hide', $bursts[1], 'Burst2', 'second dialog');
    is($x->input_focus, $bursts[0]->id, 'focus falls to the last dialog');
    $node = node_for(get_ws('Hide'), $bursts[0]);
    ok($node && !$node->{urgent}, 'last dialog is no longer urgent');
    ok(!get_ws('Hide')->{urgent}, 'workspace is no longer urgent in the tree');
    ok(!workspace_info('Hide')->{urgent}, 'workspace is no longer urgent in get_workspaces');

    kill_dialog('Hide', $bursts[0], 'Burst1', 'last dialog');
    is($x->input_focus, $parent->id, 'focus returns to the parent');

    # Closing an urgent dialog while its workspace is still hidden.
    select_ws('Left');
    my $lonely = new_dialog($parent, undef, wm_class => 'BurstE');
    map_dialog($lonely);
    $node = check_placement($lonely, 'Hide', 'lone dialog opens on the hidden parent workspace');
    ok($node && $node->{urgent}, 'lone dialog is urgent');
    ok(workspace_info('Hide')->{urgent}, 'hidden workspace is urgent again');
    kill_dialog('Hide', $lonely, 'BurstE', 'lone dialog');
    ok(!get_ws('Hide')->{urgent}, 'hidden workspace is calm after the kill');
    ok(!workspace_info('Hide')->{urgent}, 'hidden workspace is calm in get_workspaces');
    is(focused_ws(), 'Left', 'no switch happened');
    is($x->input_focus, $anchor->id, 'keyboard focus never left the source');

    # The same burst on the visible workspace of the other output.
    my $first = new_dialog($right_parent, undef, wm_class => 'BurstR1');
    map_dialog($first);
    my $second = new_dialog($right_parent, undef, wm_class => 'BurstR2');
    map_dialog($second);
    for my $test ([$first, 'R1'], [$second, 'R2']) {
        my ($dialog, $label) = @$test;
        $node = check_placement($dialog, 'Right', "dialog $label opens on the other visible workspace");
        ok($node && !$node->{urgent}, "dialog $label is not urgent");
    }
    ok(!get_ws('Right')->{urgent} && !workspace_info('Right')->{urgent}, 'other workspace is not urgent');
    is(focused_ws(), 'Left', 'workspace focus stays on the source output');
    is($x->input_focus, $anchor->id, 'keyboard focus stays on the source output');

    select_ws('Right');
    sync_with_i3;
    is($x->input_focus, $second->id, 'switching focuses the newest dialog on the other output');
    kill_dialog('Right', $second, 'BurstR2', 'newest dialog over there');
    is($x->input_focus, $first->id, 'focus falls to the next dialog over there');
    kill_dialog('Right', $first, 'BurstR1', 'last dialog over there');
    is($x->input_focus, $right_parent->id, 'focus returns to the parent over there');

    kill_all_windows;
    exit_gracefully($pid);
}

done_testing;
