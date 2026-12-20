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
# Tests that popup_during_fullscreen is judged on the workspace where a new
# window opens, so a fullscreen window elsewhere is left alone.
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

{
    for my $policy (qw(leave_fullscreen smart)) {
        my $pid = launch_with_config(i3_config(
            'fake-outputs 1024x768+0+0,1024x768+1024+0',
            'workspace Hidden output fake-0',
            'workspace Origin output fake-0',
            'workspace Visible output fake-1',
            "popup_during_fullscreen $policy",
        ));
        select_ws('Hidden');
        my $hidden = open_window;
        select_ws('Visible');
        my $visible = open_window;

        select_ws('Origin');
        my $fullscreen = open_window;
        for my $test ([$hidden, 'Hidden'], [$visible, 'Visible']) {
            my ($owner, $destination) = @$test;
            cmd '[id=' . $fullscreen->id . '] focus, fullscreen enable';
            is(node_for(get_ws('Origin'), $fullscreen)->{fullscreen_mode}, 1,
                "$policy / $destination: origin starts fullscreen");
            my $dialog = new_dialog($owner, undef);
            map_dialog($dialog);
            check_placement($dialog, $destination, "$policy: dialog opens on $destination");
            is(node_for(get_ws('Origin'), $fullscreen)->{fullscreen_mode}, 1, "$policy: origin stays fullscreen");
            is($x->input_focus, $fullscreen->id, "$policy: fullscreen keeps focus");
        }
        kill_all_windows;
        exit_gracefully($pid);
    }

    # The destination workspace itself holds a full-screen window: the policy is
    # judged there while the full-screen window on the focused workspace is left
    # alone.
    for my $policy (qw(leave_fullscreen smart)) {
        my $pid = launch_with_config(i3_config(
            'fake-outputs 1024x768+0+0,1024x768+1024+0',
            'workspace Hidden output fake-0',
            'workspace Origin output fake-0',
            'workspace Visible output fake-1',
            "popup_during_fullscreen $policy",
        ));
        select_ws('Hidden');
        my $screen = open_window;
        my $owner = open_window;
        cmd '[id=' . $screen->id . '] fullscreen enable';
        is(node_for(get_ws('Hidden'), $screen)->{fullscreen_mode}, 1,
            "$policy: destination starts fullscreen");
        select_ws('Origin');
        my $home = open_window;
        cmd '[id=' . $home->id . '] fullscreen enable';
        is(node_for(get_ws('Origin'), $home)->{fullscreen_mode}, 1,
            "$policy: origin starts fullscreen");

        my $dialog = new_dialog($owner, undef);
        map_dialog($dialog);
        my $node = check_placement($dialog, 'Hidden', "$policy: dialog opens on the hidden destination");
        ok($node && $node->{urgent}, "$policy: dialog is urgent");
        is(node_for(get_ws('Origin'), $home)->{fullscreen_mode}, 1, "$policy: origin stays fullscreen");
        is($x->input_focus, $home->id, "$policy: origin keeps keyboard focus");
        if ($policy eq 'leave_fullscreen') {
            is(node_for(get_ws('Hidden'), $screen)->{fullscreen_mode}, 0,
                "$policy: destination leaves fullscreen mode");
            select_ws('Hidden');
            sync_with_i3;
            is($x->input_focus, $dialog->id, "$policy: switching focuses the dialog first");
        } else {
            is(node_for(get_ws('Hidden'), $screen)->{fullscreen_mode}, 1,
                "$policy: destination stays fullscreen");
        }
        kill_all_windows;
        exit_gracefully($pid);
    }
}

done_testing;
