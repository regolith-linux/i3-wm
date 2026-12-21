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
# An in-place restart keeps restored layouts: names, swallow criteria and
# waiting placeholders survive, also for layouts appended to a hidden workspace
# and filled later, and for criteria that describe each other's placeholder
# captions. Real windows still fill the right containers afterwards.
# Ticket: #2414, #4352
use i3test;
use File::Temp qw(tempfile);
use JSON::XS;
use X11::XCB qw(PROP_MODE_REPLACE);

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
    my ($name, @criteria) = @_;
    return { type => 'con', name => $name, swallows => \@criteria };
}

sub leaves {
    my ($con) = @_;
    my @nodes = (@{$con->{nodes}}, @{$con->{floating_nodes}});
    return ($con) if $con->{type} eq 'con' && !@nodes;
    return map { leaves($_) } @nodes;
}

sub program {
    my ($title, $class, %args) = @_;
    my %open = (name => $title, before_map => sub {
        my ($window) = @_;
        my $value = "$class\0$class\0";
        $x->change_property(PROP_MODE_REPLACE, $window->id,
                            $x->atom(name => 'WM_CLASS')->id,
                            $x->atom(name => 'STRING')->id, 8, length($value), $value);
    });
    return open_window(%open) unless $args{hidden};
    my $window = open_window(%open, dont_map => 1);
    $window->map;
    sync_with_i3;
    return $window;
}

# Names, criteria and placeholder state of every leaf, in tree order.
sub summary {
    my ($ws) = @_;
    return [ map { {
        name => $_->{name},
        swallows => $_->{swallows},
        filled => (defined($_->{window}) && $_->{swallows} && !@{$_->{swallows}}) ? 1 : 0,
        has_window => defined($_->{window}) ? 1 : 0,
    } } leaves(get_ws($ws)) ];
}

my $bystander_ws = fresh_workspace;
my $bystander = open_window(name => 'Bystander');

# Criteria that describe the other container's placeholder caption.
my $crossed = fresh_workspace;
append_layout({ type => 'con', layout => 'splith', nodes => [
    slot('Draft', { title => '^Review$' }),
    { type => 'con', layout => 'tabbed', nodes => [ slot('Review', { title => '^Draft$' }) ] },
] });

# A workspace node appended while not shown, then partially filled.
append_layout({ type => 'workspace', name => 'restart-hidden', layout => 'splith', nodes => [
    slot('kept', { class => '^Kept$' }),
    slot('later', { class => '^Later$' }),
    slot('open', { class => '^Open$' }),
] });
is(focused_ws(), $crossed, 'the appended workspace is not shown');
my $kept = program('K', 'Kept', hidden => 1);

my %before = (crossed => summary($crossed), hidden => summary('restart-hidden'));
is_deeply([ map { $_->{has_window} } @{$before{crossed}} ], [ 1, 1 ],
          'both crossed containers wait with a placeholder');
is_deeply([ map { $_->{filled} } @{$before{hidden}} ], [ 1, 0, 0 ],
          'only the first hidden container was filled');

# Refused files before the restarts change nothing.
for my $text ('{"type": "con", "swallows": {"class": "^Kept$"}}',
              '{"type": "workspace", "name": "refused", "floating_nodes": "x"}',
              '{"type": "con", "nodes": [{"type": "workspace", "name": "refused"}]}') {
    my ($fh, $filename) = tempfile(UNLINK => 1);
    print $fh $text;
    close($fh);
    ok(!cmd("append_layout $filename")->[0]->{success}, "refused: $text");
}

for my $round (1, 2) {
    cmd 'restart';
    does_i3_live;

    is_deeply(summary($crossed), $before{crossed}, "restart $round keeps the crossed layout");
    is_deeply(summary('restart-hidden'), $before{hidden}, "restart $round keeps the hidden layout");

    my @hidden = leaves(get_ws('restart-hidden'));
    is($hidden[0]->{window}, $kept->id, "restart $round keeps the filled window in its container");
    ok(defined($_->{window}), "restart $round: $_->{name} has a window") for @hidden;

    my @bystander_ws = leaves(get_ws($bystander_ws));
    is_deeply([ map { $_->{window} } @bystander_ws ], [ $bystander->id ],
              "restart $round leaves the unrelated window on its workspace");
}

# Real windows still fill the containers whose criteria fit them.
cmd "workspace $crossed";
my $review = open_window(name => 'Review');
my $draft = open_window(name => 'Draft');
is_deeply([ map { $_->{window} } leaves(get_ws($crossed)) ], [ $review->id, $draft->id ],
          'after the restarts, the windows fill the containers that wait for them');

my $later = program('L', 'Later', hidden => 1);
my $open = program('O', 'Open', hidden => 1);
my @hidden = leaves(get_ws('restart-hidden'));
is_deeply([ map { $_->{window} } @hidden ], [ $kept->id, $later->id, $open->id ],
          'after the restarts, the hidden layout is filled in place');
is_deeply([ map { $_->{swallows} } @hidden ], [ [], [], [] ],
          'no swallow entries are left after filling');

done_testing;
