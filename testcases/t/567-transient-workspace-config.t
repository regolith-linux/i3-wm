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
# Tests the transient_workspace configuration directive.
# Ticket: #4242
use i3test i3_autostart => 0;
use File::Temp qw(tempfile);
use IPC::Run qw(run);

sub i3_config {
    return "# i3 config file (v4)\n" .
        "font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1\n" .
        join("\n", @_) . "\n";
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
    my $bad_line = 'transient_workspace nowhere';
    my ($conf, $config_path) = tempfile(UNLINK => 1);
    print {$conf} i3_config($bad_line);
    close $conf;
    my $diagnostic;
    {
        local $SIG{CHLD} = 'DEFAULT';
        run ['i3', '-C', '-c', $config_path], '>&', \$diagnostic;
        ok(($? >> 8) != 0 && ($? & 127) == 0, 'i3 -C exits with a config error');
    }
    like($diagnostic, qr/\Q$bad_line\E/, 'diagnostic identifies the invalid line');

    sub has_nagbar {
        my ($pid) = @_;
        # The upstream assignment testcase likewise identifies the nagbar by
        # process name and its relationship to the i3 instance under test.
        for my $path (glob '/proc/[0-9]*/stat') {
            open my $stat, '<', $path or next;
            my $line = <$stat>;
            return 1 if defined($line) && $line =~ /^\d+ \(i3-nagbar\) \S $pid /;
        }
        return 0;
    }

    for my $mode ('', 'parent', 'focused', 'invalid', 'focused then invalid') {
        my @lines = $mode =~ /invalid/
            ? ($mode =~ /^focused/ ? ('transient_workspace focused', $bad_line) : ($bad_line))
            : $mode ? ("transient_workspace $mode") : ();
        my $pid = launch_with_config(i3_config(@lines));
        if ($mode =~ /invalid/) {
            my $nagbar;
            for (1 .. 100) {
                last if $nagbar = has_nagbar($pid);
                sleep 0.02;
            }
            ok($nagbar, 'running i3 opens its config-error nagbar');
        }

        my $destination = fresh_workspace;
        my $owner = open_window;
        my $source = fresh_workspace;
        my $anchor = open_window;
        my $dialog = new_dialog($owner, undef);
        map_dialog($dialog);

        my $label = $mode || 'default';
        if ($mode =~ /^focused/) {
            my $node = check_placement($dialog, $source, "$label uses the focused workspace");
            is($x->input_focus, $dialog->id, "$label focuses the dialog");
            ok($node && !$node->{urgent}, "$label leaves the dialog non-urgent");
            ok(!workspace_info($source)->{urgent} && !workspace_info($destination)->{urgent},
                "$label leaves both workspaces non-urgent");
        } else {
            check_placement($dialog, $destination, "$label uses the parent workspace");
            is($x->input_focus, $anchor->id, "$label preserves existing focus");
        }
        kill_all_windows;
        exit_gracefully($pid);
    }
}

done_testing;
