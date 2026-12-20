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
# Tests that parents hidden in the scratchpad, sticky parents and dock clients
# do not decide the workspace of a new window, while a shown scratchpad window
# does.
# Ticket: #4242
use i3test i3_autostart => 0;
use File::Temp qw(tempfile);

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

# Starts a startup sequence on the focused workspace (like t/175) and returns
# its ID, as received by the launched process.
sub start_sequence {
    my ($file, $path) = tempfile(UNLINK => 1);
    my $reply = cmd qq{exec echo \$DESKTOP_STARTUP_ID >$path};
    ok($reply->[0]{success}, 'startup command accepted');
    for (1 .. 100) {
        if (-s $path) {
            my $id = <$file>;
            chomp $id;
            return $id if length $id;
        }
        sleep 0.02;
    }
    fail('startup sequence ID was received');
    return '';
}

sub tag_startup {
    my ($window, $id) = @_;
    $x->change_property(0, $window->id, $x->atom(name => '_NET_STARTUP_ID')->id,
        $x->atom(name => 'UTF8_STRING')->id, 8, length($id), $id);
}

{
    my $pid = launch_with_config(i3_config(
        'fake-outputs 1024x768+0+0,1024x768+1024+0',
        'workspace Home output fake-1',
        'workspace Current output fake-0',
    ));
    my $home = 'Home';
    select_ws($home);
    my $scratch = open_window;
    cmd 'move scratchpad';
    check_placement($scratch, '__i3_scratch', 'parent is hidden in scratchpad');

    my $leader_ws = fresh_workspace;
    my $leader = open_window;
    my $startup_ws = fresh_workspace;
    open_window;
    my $id = start_sequence();
    my $current = 'Current';
    select_ws($current);
    open_window;

    my $dialog = new_dialog($scratch, $leader);
    tag_startup($dialog, $id);
    map_dialog($dialog);
    check_placement($dialog, $startup_ws, 'hidden scratch parent falls through to startup, ahead of focused workspace');

    $dialog = new_dialog($scratch, undef);
    map_dialog($dialog);
    check_placement($dialog, $current, 'hidden scratch parent falls through to focused workspace');

    # Confirm the dock is managed before using it as a transient target.
    my $dock = open_window(window_type => $x->atom(name => '_NET_WM_WINDOW_TYPE_DOCK'));
    ok(grep($_->{window} == $dock->id, get_dock_clients()), 'parent is managed as a dock');
    $dialog = new_dialog($dock, $leader);
    map_dialog($dialog);
    check_placement($dialog, $current, 'dock parent falls through to focused workspace');

    select_ws($home);
    my $sticky = open_floating_window(rect => [1150, 100, 200, 120]);
    cmd '[id=' . $sticky->id . '] sticky enable';
    my $sticky_node = check_placement($sticky, $home, 'sticky parent is on the other output');
    ok($sticky_node && $sticky_node->{sticky}, 'parent is sticky');
    my $reply = cmd '[id=' . $scratch->id . '] scratchpad show';
    ok($reply->[0]{success}, 'showed the scratchpad parent');
    check_placement($scratch, $home, 'shown scratch parent belongs to this workspace');

    select_ws($current);
    check_placement($scratch, $home, 'shown parent stays on the visible workspace after focus leaves');
    $dialog = new_dialog($sticky, $leader);
    map_dialog($dialog);
    check_placement($dialog, $current, 'sticky parent falls through to focused workspace');

    $dialog = new_dialog($scratch, undef);
    map_dialog($dialog);
    check_placement($dialog, $home, 'dialog follows the shown scratchpad parent');
    kill_all_windows;
    exit_gracefully($pid);
}

done_testing;
