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
# Tests the order in which the workspace of a new window is chosen: layout
# placeholders, assign, _NET_WM_DESKTOP, the parent's workspace, the startup
# workspace and finally the focused workspace.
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

sub hint32 {
    my ($window, $name, $type, $value) = @_;
    $x->change_property(0, $window->id, $x->atom(name => $name)->id,
        $x->atom(name => $type)->id, 32, 1, pack('L', $value));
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
    my $pid = launch_with_config(i3_config('assign [class="^Swallowed$"] workspace Assign'));
    my $owner_ws = fresh_workspace;
    my $owner = open_window;

    my $swallow_ws = fresh_workspace;
    my ($file, $path) = tempfile(UNLINK => 1);
    print {$file} '{"type":"con","name":"Vacancy","swallows":[{"class":"^Swallowed$"}]}';
    close $file;
    my $reply = cmd "append_layout $path";
    ok($reply->[0]{success}, 'installed swallow placeholder');
    my $placeholder_id = get_ws($swallow_ws)->{nodes}[0]{id};

    fresh_workspace;
    my $dialog = new_dialog($owner, undef, wm_class => 'Swallowed');
    map_dialog($dialog);
    my $node = check_placement($dialog, $swallow_ws, 'swallow wins over assign');
    is($node && $node->{id}, $placeholder_id, 'dialog occupied the placeholder');

    my $control = new_dialog($owner, undef);
    map_dialog($control);
    check_placement($control, $owner_ws, 'unmatched dialog takes the parent branch');
    kill_all_windows;
    exit_gracefully($pid);
}

{
    my $pid = launch_with_config(i3_config(
        'fake-outputs 1024x768+0+0,1024x768+1024+0',
        'workspace 10 output fake-0',
        'workspace 20 output fake-0',
        'workspace 30 output fake-1',
        'workspace 40 output fake-0',
        'workspace 50 output fake-0',
        'assign [class="^ByWorkspace$"] workspace 40',
        'assign [class="^ByOutput$"] output fake-1',
    ));
    select_ws('30');
    open_window;
    select_ws('10');
    open_window;
    select_ws('20');
    my $owner = open_window;
    select_ws('50');
    open_window;

    for my $test ([ByWorkspace => '40'], [ByOutput => '30']) {
        my ($class, $expected) = @$test;
        my $dialog = new_dialog($owner, undef, wm_class => $class);
        hint32($dialog, '_NET_WM_DESKTOP', 'CARDINAL', 0);
        map_dialog($dialog);
        check_placement($dialog, $expected, "$class beats desktop index 0");
    }
    my $control = new_dialog($owner, undef);
    hint32($control, '_NET_WM_DESKTOP', 'CARDINAL', 0);
    map_dialog($control);
    check_placement($control, '10', 'index 0 is a valid, distinct placement without assign');
    $control = new_dialog($owner, undef);
    map_dialog($control);
    check_placement($control, '20', 'unassigned dialog takes the parent branch');
    kill_all_windows;
    exit_gracefully($pid);
}

{
    my $pid = launch_with_config(i3_config(
        'fake-outputs 1024x768+0+0,1024x768+1024+0',
        'workspace Other output fake-1',
        'for_window [class="^MarkDialog$"] mark Arrived',
    ));
    select_ws('10');
    open_window;
    select_ws('20');
    my $owner = open_window;
    select_ws('30');
    open_window;

    my $indexed = new_dialog($owner, undef);
    hint32($indexed, '_NET_WM_DESKTOP', 'CARDINAL', 0);
    map_dialog($indexed);
    check_placement($indexed, '10', 'existing desktop index 0 wins over parent');

    my $invalid = new_dialog($owner, undef, wm_class => 'MarkDialog');
    hint32($invalid, '_NET_WM_DESKTOP', 'CARDINAL', 9999);
    map_dialog($invalid);
    my $node = check_placement($invalid, '20', 'unknown desktop index falls through to parent');
    ok($node && grep($_ eq 'Arrived', @{$node->{marks}}), 'for_window matched the placed dialog');

    select_ws('Other');
    my $other_owner = open_window;
    select_ws('30');
    my $all = new_dialog($other_owner, undef);
    hint32($all, '_NET_WM_DESKTOP', 'CARDINAL', 0xffffffff);
    map_dialog($all);
    check_placement($all, 'Other', 'all-desktops value does not override parent placement');

    kill_all_windows;
    exit_gracefully($pid);
}

{
    my $pid = launch_with_config(i3_config());

    my $owner_ws = fresh_workspace;
    my $owner = open_window;
    my $startup_ws = fresh_workspace;
    open_window;
    my $id = start_sequence();
    my $here = fresh_workspace;
    open_window;

    my $dialog = new_dialog($owner, undef);
    tag_startup($dialog, $id);
    map_dialog($dialog);
    check_placement($dialog, $owner_ws, 'managed parent outranks startup workspace');
    kill_all_windows;
    exit_gracefully($pid);
}

{
    my $pid = launch_with_config(i3_config());

    my $startup_ws = fresh_workspace;
    open_window;
    my $id = start_sequence();
    my $owner_ws = fresh_workspace;
    my $owner = open_window;
    fresh_workspace;
    open_window;

    my $dialog = new_dialog(undef, undef);
    tag_startup($dialog, $id);
    map_dialog($dialog);
    check_placement($dialog, $startup_ws, 'startup workspace outranks focused workspace');

    my $control = new_dialog($owner, undef);
    map_dialog($control);
    check_placement($control, $owner_ws, 'parent branch also works in the same configuration');
    kill_all_windows;
    exit_gracefully($pid);
}

done_testing;
