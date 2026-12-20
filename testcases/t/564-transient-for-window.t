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
# Tests that focus and urgency of a window which opened next to its parent
# follow the workspace where for_window finally puts it.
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
    sub assert_calm {
        my ($name) = @_;
        for my $ws ('Left', 'Right', 'Store', 'Attic') {
            ok(!get_ws($ws)->{urgent}, "$name: $ws is not urgent in the tree");
            my $info = workspace_info($ws);
            ok($info && !$info->{urgent}, "$name: $ws is not urgent in get_workspaces");
        }
    }

    my $pid = launch_with_config(i3_config(
        'fake-outputs 1024x768+0+0,1024x768+1024+0',
        'workspace Left output fake-0',
        'workspace Right output fake-1',
        'force_display_urgency_hint 0 ms',
        'for_window [class="^ToLeft$"] move to workspace Left',
        'for_window [class="^ToRight$"] move to workspace Right',
        'for_window [class="^ToStore$"] move to workspace Store',
    ));

    select_ws('Store');
    my $stored = open_window;
    select_ws('Attic');
    my $hidden_parent = open_window;
    select_ws('Right');
    my $right_anchor = open_window;
    select_ws('Left');
    my $anchor = open_window;

    # A hidden parent with the dialog moved to the focused workspace.
    my $moved_home = new_dialog($hidden_parent, undef, wm_class => 'ToLeft');
    map_dialog($moved_home);
    my $node = check_placement($moved_home, 'Left', 'moved dialog lands on the focused workspace');
    ok($node && !$node->{urgent}, 'moved dialog is not urgent');
    assert_calm('moved to focused');
    is(focused_ws(), 'Left', 'workspace focus stays on the source');
    is($x->input_focus, $anchor->id, 'keyboard focus stays on the source');

    # A focused parent with the dialog moved to a hidden workspace.
    my $focused_parent = open_window;
    my $banished = new_dialog($focused_parent, undef, wm_class => 'ToStore');
    map_dialog($banished);
    $node = check_placement($banished, 'Store', 'moved dialog lands on the hidden workspace');
    ok($node && $node->{urgent}, 'moved dialog is urgent in the tree');
    ok(get_ws('Store')->{urgent}, 'hidden workspace is urgent in the tree');
    my $info = workspace_info('Store');
    ok($info && !$info->{visible} && $info->{urgent}, 'hidden workspace is urgent in get_workspaces');
    is(focused_ws(), 'Left', 'workspace focus stays after the move away');
    is($x->input_focus, $focused_parent->id, 'keyboard focus stays after the move away');

    select_ws('Store');
    sync_with_i3;
    is($x->input_focus, $banished->id, 'switching focuses the moved dialog first');
    select_ws('Left');

    # A hidden parent with the dialog moved to the other visible workspace.
    my $sent_over = new_dialog($hidden_parent, undef, wm_class => 'ToRight');
    map_dialog($sent_over);
    $node = check_placement($sent_over, 'Right', 'moved dialog lands on the other visible workspace');
    ok($node && !$node->{urgent}, 'dialog on the other output is not urgent');
    assert_calm('moved to other output');
    is(focused_ws(), 'Left', 'workspace focus stays on the source output');
    is($x->input_focus, $focused_parent->id, 'keyboard focus stays on the source output');

    select_ws('Right');
    sync_with_i3;
    is($x->input_focus, $sent_over->id, 'entering the other workspace focuses the moved dialog');
    select_ws('Left');

    # A focused parent with the dialog moved to the other visible workspace.
    my $pushed_over = new_dialog($focused_parent, undef, wm_class => 'ToRight');
    map_dialog($pushed_over);
    $node = check_placement($pushed_over, 'Right', 'second dialog lands on the other visible workspace');
    ok($node && !$node->{urgent}, 'second dialog is not urgent');
    assert_calm('focused parent moved over');
    is(focused_ws(), 'Left', 'workspace focus stays after the sideways move');
    is($x->input_focus, $focused_parent->id, 'keyboard focus stays after the sideways move');

    select_ws('Right');
    sync_with_i3;
    is($x->input_focus, $pushed_over->id, 'entering the other workspace focuses the newest arrival');
    select_ws('Left');

    kill_all_windows;
    exit_gracefully($pid);

    # With transient_workspace focused, a for_window move behaves as it does today.
    $pid = launch_with_config(i3_config(
        'transient_workspace focused',
        'force_display_urgency_hint 0 ms',
        'for_window [class="^ToHere$"] move to workspace Here',
        'for_window [class="^ToElsewhere$"] move to workspace Elsewhere',
    ));
    select_ws('Elsewhere');
    my $far_parent = open_window;
    select_ws('Here');
    my $here_anchor = open_window;

    my $plain = new_dialog($far_parent, undef, wm_class => 'ToHere');
    map_dialog($plain);
    check_placement($plain, 'Here', 'focused mode still opens beside the focused workspace');
    is($x->input_focus, $plain->id, 'focused mode still focuses the dialog');
    $node = node_for(get_ws('Here'), $plain);
    ok($node && !$node->{urgent}, 'focused mode leaves the dialog non-urgent');

    my $sent_away = new_dialog($far_parent, undef, wm_class => 'ToElsewhere');
    map_dialog($sent_away);
    $node = check_placement($sent_away, 'Elsewhere', 'focused mode still honours the move away');
    ok($node && !$node->{urgent}, 'focused mode does not flag the moved dialog');
    ok(!workspace_info('Elsewhere')->{urgent}, 'focused mode does not flag the hidden workspace');
    is(focused_ws(), 'Here', 'focused mode keeps workspace focus after the move');
    is($x->input_focus, $plain->id, 'focused mode keeps keyboard focus after the move');

    kill_all_windows;
    exit_gracefully($pid);
}

done_testing;
