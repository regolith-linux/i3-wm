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
# Tests that floating windows mapped at (0, 0) are centered over the window
# they belong to (WM_TRANSIENT_FOR first, then WM_CLIENT_LEADER).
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
    sub midpoint {
        my ($rect) = @_;
        return [$rect->{x} + int($rect->{width}/2), $rect->{y} + int($rect->{height}/2)];
    }

    sub check_center {
        my ($dialog, $workspace, $expected, $name) = @_;
        my $node = check_placement($dialog, $workspace, "$name: workspace");
        is_deeply($node && midpoint($node->{rect}), $expected, "$name: midpoint");
    }

    for my $mode ('', 'focused') {
        my @directive = $mode ? "transient_workspace $mode" : ();
        my $pid = launch_with_config(i3_config(
            'fake-outputs 1024x768+0+0,1024x768+1024+0',
            'workspace Left output fake-0',
            'workspace Right output fake-1',
            'default_border none',
            'default_floating_border none',
            @directive,
        ));
        select_ws('Right');
        my $owner = open_floating_window(rect => [1200, 114, 300, 200]);
        my $leader = open_floating_window(rect => [1450, 360, 300, 200]);

        select_ws('Left');
        open_window;
        my $utility = $x->atom(name => '_NET_WM_WINDOW_TYPE_UTILITY');
        my $dialog = new_dialog($owner, $leader, rect => [0, 0, 100, 80], window_type => $utility);
        map_dialog($dialog);
        my $owner_center = midpoint(node_for(get_ws('Right'), $owner)->{rect});

        if ($mode eq 'focused') {
            $owner_center->[0] -= 1024;
            check_center($dialog, 'Left', $owner_center, 'focused mode preserves the relative output position');
        } else {
            check_center($dialog, 'Right', $owner_center, 'origin dialog centres over transient parent ahead of leader');

            my $unmapped = new_dialog($owner, undef);
            my $through_hop = new_dialog($unmapped, $leader, rect => [0, 0, 100, 80], window_type => $utility);
            map_dialog($through_hop);
            check_center($through_hop, 'Right', $owner_center, 'resolved ancestor supplies centre across an unmanaged hop');

            my $by_leader = new_dialog(undef, $leader, rect => [0, 0, 100, 80], window_type => $utility);
            map_dialog($by_leader);
            check_center($by_leader, 'Right', midpoint(node_for(get_ws('Right'), $leader)->{rect}), 'leader supplies centre');

            my $without_owner = new_dialog(undef, undef, rect => [0, 0, 100, 80], window_type => $utility);
            map_dialog($without_owner);
            check_center($without_owner, 'Left', midpoint(get_ws('Left')->{rect}), 'unparented dialog keeps workspace centring');

            my $positioned = new_dialog($owner, undef, rect => [1700, 270, 100, 80], window_type => $utility);
            map_dialog($positioned);
            check_center($positioned, 'Right', [1750, 310], 'explicit position on destination output is kept');
        }
        kill_all_windows;
        exit_gracefully($pid);
    }
}

done_testing;
