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
# Workspace gaps survive a save and restore round trip. i3-save-tree --output
# writes each workspace node with its name and the five gap offsets from
# get_tree. append_layout starts from the gaps configured for the final
# workspace name, replaces them with the sides and inner value from the file
# and uses outer for the sides the file does not name.
# Ticket: #5357
use i3test i3_config => <<EOT;
# i3 config file (v4)
font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1

fake-outputs 1024x768+0+0,1280x800+1024+0
gaps inner 10
gaps outer 4
workspace gapws gaps inner 20
workspace gapws gaps top 6
workspace renamed_1 gaps inner 15
EOT
use File::Temp qw(tempfile);
use IPC::Run qw(run);
use JSON::XS;
use X11::XCB qw(PROP_MODE_REPLACE);

my @sides = qw(bottom inner left right top);

# Writes a layout node with its keys in the order i3-save-tree uses: "type"
# first and the child lists last.
my $json_value = JSON::XS->new->allow_nonref;
sub layout_json {
    my ($value) = @_;
    return '[' . join(', ', map { layout_json($_) } @$value) . ']' if ref($value) eq 'ARRAY';
    return $json_value->encode($value) if ref($value) ne 'HASH';
    my $rank = sub { $_[0] eq 'type' ? 0 : ($_[0] =~ /nodes$/ ? 2 : 1) };
    my @keys = sort { $rank->($a) <=> $rank->($b) || $a cmp $b } keys %$value;
    return '{' . join(', ', map { $json_value->encode($_) . ': ' . layout_json($value->{$_}) } @keys) . '}';
}

sub append_layout {
    my (@nodes) = @_;
    my ($fh, $filename) = tempfile(UNLINK => 1);
    print $fh join("\n", map { layout_json($_) } @nodes);
    close($fh);
    my $reply = cmd "append_layout $filename";
    ok($reply->[0]->{success}, 'append_layout succeeded');
}

sub slot {
    my ($class) = @_;
    return { type => 'con', name => $class, swallows => [ { class => "^$class\$" } ] };
}

sub program {
    my ($class) = @_;
    return open_window(name => $class, before_map => sub {
        my ($window) = @_;
        my $value = "$class\0$class\0";
        $x->change_property(PROP_MODE_REPLACE, $window->id,
                            $x->atom(name => 'WM_CLASS')->id,
                            $x->atom(name => 'STRING')->id, 8, length($value), $value);
    });
}

sub tree_gaps {
    my ($ws) = @_;
    my $gaps = get_ws($ws)->{gaps};
    return { map { ($_ => $gaps->{$_}) } @sides };
}

# Gaps a workspace of this name gets when it is opened by command.
sub configured_gaps {
    my ($name) = @_;
    my $old = focused_ws();
    cmd "workspace $name";
    my $gaps = tree_gaps($name);
    cmd "workspace $old";
    return $gaps;
}

# Runs i3-save-tree and returns the JSON values of its output, without the
# comment lines.
sub save_tree {
    my (@args) = @_;
    local $ENV{PERL5LIB} = join(':', grep { !ref } @INC);
    local $ENV{I3SOCK} = get_socket_path();
    my ($stdout, $stderr);
    run [ 'i3-save-tree', @args ], '>', \$stdout, '2>', \$stderr;
    is($stderr, '', "i3-save-tree @args reports no error");
    $stdout =~ s{^\s*//.*$}{}mg;
    return JSON::XS->new->incr_parse($stdout);
}

# Distances between the only window's container and the edges of its output,
# which depend on the gaps but not on the size of the output.
sub leaf_insets {
    my ($ws) = @_;
    my $con = get_ws($ws);
    my ($output) = grep { $_->{name} eq $con->{output} } @{i3(get_socket_path())->get_outputs->recv};
    my $outer = $output->{rect};
    $con = $con->{nodes}->[0] while @{$con->{nodes}};
    my $rect = $con->{rect};
    return {
        left => $rect->{x} - $outer->{x},
        top => $rect->{y} - $outer->{y},
        right => $outer->{x} + $outer->{width} - $rect->{x} - $rect->{width},
        bottom => $outer->{y} + $outer->{height} - $rect->{y} - $rect->{height},
    };
}

sub set_swallows {
    my ($node, $class) = @_;
    my @children = @{$node->{nodes} // []};
    if ($node->{type} eq 'con' && !@children) {
        $node->{swallows} = [ { class => "^$class\$" } ];
    }
    set_swallows($_, $class) for @children, @{$node->{floating_nodes} // []};
}

################################################################################
# i3-save-tree --output writes the name and the five gap offsets.
################################################################################

cmd 'focus output fake-1';
cmd 'workspace save-gaps';
my $saved_window = program('Saved');
cmd 'gaps inner current set 16';
cmd 'gaps top current set 9';
cmd 'gaps left current set 1';
cmd 'gaps right current plus 3';
cmd 'gaps bottom current minus 1';
my $saved_gaps = tree_gaps('save-gaps');
is_deeply($saved_gaps, { inner => 6, top => 5, right => 3, bottom => -1, left => -3 },
          'get_tree reports the gaps as offsets from the global gaps');
cmd 'workspace save-zero';
program('Zero');
cmd 'workspace save-gaps';

my @dump = save_tree('--output', 'fake-1');
my %by_name = map { ($_->{name} => $_) } grep { $_->{type} eq 'workspace' } @dump;
ok(exists($by_name{'save-gaps'}), 'the workspace is dumped with its name');
ok(exists($by_name{'save-zero'}), 'the second workspace is dumped with its name');
is_deeply([ sort keys %{$by_name{'save-gaps'}->{gaps}} ], \@sides, 'exactly five gap keys, no outer');
is_deeply($by_name{'save-gaps'}->{gaps}, $saved_gaps, 'the gap values are those of get_tree');
is_deeply($by_name{'save-zero'}->{gaps}, { map { ($_ => 0) } @sides },
          'gaps are written even when they are all zero');

my @workspace_dump = save_tree('--workspace', 'save-gaps');
ok(@workspace_dump > 0, 'the workspace dump holds nodes');
is(scalar(grep { $_->{type} eq 'workspace' || exists($_->{gaps}) } @workspace_dump), 0,
   'a --workspace dump has no workspace node and no gaps');

# Restore the saved workspace on the other output, under its saved name.
my $saved_insets = leaf_insets('save-gaps');
ok($saved_insets->{left} != $saved_insets->{right}, 'the side gaps shape the window');
my $node = $by_name{'save-gaps'};
set_swallows($node, 'Saved');
$saved_window->destroy;
sync_with_i3;
cmd 'workspace save-zero';
ok(!grep({ $_ eq 'save-gaps' } @{get_workspace_names()}), 'the saved workspace is gone');

cmd 'focus output fake-0';
fresh_workspace;
append_layout($node);
cmd 'workspace save-gaps';
is(get_ws('save-gaps')->{output}, 'fake-0', 'the workspace was restored on the other output');
is_deeply(tree_gaps('save-gaps'), $saved_gaps, 'the restored workspace has its saved gaps');
program('Saved');
is_deeply(leaf_insets('save-gaps'), $saved_insets, 'the window keeps the same gaps on the smaller output');

################################################################################
# append_layout starts from the configuration for the final name.
################################################################################

my $start = fresh_workspace;
my $configured = configured_gaps('gapws');
isnt($configured->{inner}, 0, 'the configuration gives gapws an inner gap');
append_layout({ type => 'workspace', name => 'gapws', gaps => { left => 2, outer => -1 }, nodes => [ slot('G') ] });
is_deeply(tree_gaps('gapws'),
          { inner => $configured->{inner}, top => -1, right => -1, bottom => -1, left => 2 },
          'inner from the configuration, left from the file, outer for the other sides');

append_layout({ type => 'workspace', name => 'nogaps', nodes => [ slot('N') ] });
is_deeply(tree_gaps('nogaps'), configured_gaps('unconfigured'),
          'without gaps in the file, the workspace gets what the command would give');

append_layout({ type => 'workspace', name => 'negative', gaps => { inner => -4, top => -2 }, nodes => [ slot('M') ] });
is_deeply(tree_gaps('negative'), { inner => -4, top => -2, right => 0, bottom => 0, left => 0 },
          'negative offsets are kept');

my $renamed_config = configured_gaps('renamed_1');
cmd 'workspace renamed';
program('Renamed');
cmd "workspace $start";
append_layout({ type => 'workspace', name => 'renamed', gaps => { top => 3 }, nodes => [ slot('R') ] });
ok(grep({ $_ eq 'renamed_1' } @{get_workspace_names()}), 'the clashing name got a suffix');
is_deeply(tree_gaps('renamed_1'), { %$renamed_config, top => 3 },
          'the gaps start from the configuration for the suffixed name');
is(tree_gaps('renamed')->{inner}, 0, 'the existing workspace keeps its gaps');

done_testing;
