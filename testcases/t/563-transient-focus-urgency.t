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
# Tests focus and urgency of windows which open on the workspace of their
# parent: on a hidden workspace they are urgent and on any workspace without
# focus they come first in its focus order, without taking the focus. On the
# focused workspace the usual focus rules apply. See also
# t/568-transient-dialog-burst.t.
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

sub hint32 {
    my ($window, $name, $type, $value) = @_;
    $x->change_property(0, $window->id, $x->atom(name => $name)->id,
        $x->atom(name => $type)->id, 32, 1, pack('L', $value));
}

{
    my $pid = launch_with_config(i3_config());

    my $destination = fresh_workspace;
    my $owner = open_window;
    my $second = open_window;
    my $third = open_window;
    cmd '[id=' . $second->id . '] focus';
    is($x->input_focus, $second->id, 'focus history differs from insertion order');

    my $source = fresh_workspace;
    my $anchor = open_window;
    my $dialog = new_dialog($owner, undef);
    map_dialog($dialog);
    my $node = check_placement($dialog, $destination, 'dialog opens on the hidden parent workspace');
    ok($node && $node->{urgent}, 'dialog is urgent in the tree');
    ok(get_ws($destination)->{urgent}, 'workspace is urgent in the tree');
    my $info = workspace_info($destination);
    ok($info && !$info->{visible} && $info->{urgent}, 'hidden workspace is urgent in get_workspaces');
    is(focused_ws(), $source, 'workspace focus stays at the source');
    is($x->input_focus, $anchor->id, 'keyboard focus stays at the source');

    select_ws($destination);
    is($x->input_focus, $dialog->id, 'workspace switch focuses the dialog first');
    kill_all_windows;
    exit_gracefully($pid);
}

{
    my $pid = launch_with_config(i3_config(
        'fake-outputs 1024x768+0+0,1024x768+1024+0',
        'workspace Left output fake-0',
        'workspace Right output fake-1',
    ));
    select_ws('Right');
    my $owner = open_window;
    open_window;
    select_ws('Left');
    my $anchor = open_window;

    my $info = workspace_info('Right');
    ok($info && $info->{visible} && !$info->{focused}, 'target is visible and unfocused');
    my $dialog = new_dialog($owner, undef);
    map_dialog($dialog);
    my $node = check_placement($dialog, 'Right', 'dialog opens on the other visible workspace');
    ok($node && !$node->{urgent}, 'dialog is not urgent');
    ok(!get_ws('Right')->{urgent} && !workspace_info('Right')->{urgent}, 'target workspace is not urgent');
    ok(!get_ws('Left')->{urgent} && !workspace_info('Left')->{urgent}, 'source workspace is not urgent');
    is(focused_ws(), 'Left', 'workspace focus stays on the source output');
    is($x->input_focus, $anchor->id, 'keyboard focus stays on the source output');

    select_ws('Right');
    is($x->input_focus, $dialog->id, 'entering the visible workspace focuses the dialog first');
    kill_all_windows;
    exit_gracefully($pid);
}

{
    my $pid = launch_with_config(i3_config('no_focus [class="^NoFocus$"]'));
    my $here = fresh_workspace;
    my $owner = open_window;
    my $dialog = new_dialog($owner, undef);
    map_dialog($dialog);
    check_placement($dialog, $here, 'dialog opens on the focused workspace');
    is($x->input_focus, $dialog->id, 'ordinary dialog receives focus');

    my $no_focus = new_dialog($owner, undef, wm_class => 'NoFocus');
    map_dialog($no_focus);
    check_placement($no_focus, $here, 'no_focus dialog opens on the same workspace');
    is($x->input_focus, $dialog->id, 'no_focus withholds keyboard focus');

    my $zero_time = new_dialog($owner, undef);
    hint32($zero_time, '_NET_WM_USER_TIME', 'CARDINAL', 0);
    map_dialog($zero_time);
    check_placement($zero_time, $here, 'zero-user-time dialog opens on the same workspace');
    is($x->input_focus, $dialog->id, 'user time zero withholds keyboard focus');
    kill_all_windows;
    exit_gracefully($pid);
}

done_testing;
