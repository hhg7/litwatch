package LitWatch::Store;
# Everything LitWatch keeps between runs, in one directory ($LITWATCH_HOME,
# default ~/.litwatch):
#   interests.json   the user's topics, weights, threshold and sources
#   papers.jsonl     every paper ever fetched, one JSON object per line, so that
#                    evaluation can re-score old papers after the weights change
#   judgments.tsv    the user's relevant/irrelevant calls: the ground truth
#                    for the confusion matrix. Append-only; when an id appears
#                    twice, the later line wins, so a correction is a new line.
use strict;
use warnings;
use JSON::PP ();
use POSIX qw(strftime);
use Stats::LikeR qw(read_table);

my $JSON = JSON::PP->new->utf8->canonical;

sub new {
	my ($class, %opt) = @_;
	my $home = $opt{home} // $ENV{LITWATCH_HOME} // "$ENV{HOME}/.litwatch";
	mkdir $home unless -d $home;
	die "cannot create $home: $!\n" unless -d $home;
	return bless { home => $home }, $class;
}

sub home { $_[0]{home} }

sub config {
	my ($self) = @_;
	my $f = "$self->{home}/interests.json";
	open my $fh, '<:raw', $f
		or die "$f not found: copy interests.example.json there and edit it.\n";
	local $/;
	my $cfg = $JSON->decode(<$fh>);
	die "$f: no topics\n" unless @{ $cfg->{topics} // [] };
	die "$f: no numeric threshold\n" unless ($cfg->{threshold} // '') =~ /^-?[\d.]+$/;
	return $cfg;
}

# Returns { id => paper }.
sub papers {
	my ($self) = @_;
	my $f = "$self->{home}/papers.jsonl";
	return {} unless -e $f;
	open my $fh, '<:raw', $f or die "$f: $!\n";
	my %p;
	while (<$fh>) {
		next unless /\S/;
		my $r = $JSON->decode($_);
		$p{ $r->{id} } = $r;
	}
	return \%p;
}

# Appends the papers not already stored; returns how many were new.
sub add_papers {
	my ($self, $papers) = @_;
	my $have = $self->papers;
	my $today = strftime '%Y-%m-%d', localtime;
	open my $fh, '>>:raw', "$self->{home}/papers.jsonl" or die "papers.jsonl: $!\n";
	my $n = 0;
	for my $p (@$papers) {
		next if $have->{ $p->{id} };
		print $fh $JSON->encode({ %$p, first_seen => $today }), "\n";
		$n++;
	}
	close $fh;
	return $n;
}

# Returns { id => { relevant => 0|1, reviewed_as => 'hit'|'sample', date } },
# read with Stats::LikeR::read_table.
sub judgments {
	my ($self) = @_;
	my $f = "$self->{home}/judgments.tsv";
	return {} unless -s $f;
	my %j;
	$j{ $_->{id} } = $_ for @{ read_table($f, sep => "\t") };    # later lines overwrite earlier
	return \%j;
}

# $rows: [ { id, relevant (0|1), reviewed_as } ]
#   reviewed_as = 'hit'    the paper was shown because it scored at/above threshold
#               = 'sample' it was below threshold and drawn at random for review;
#                          LitWatch::Eval uses this to estimate recall honestly.
sub add_judgments {
	my ($self, $rows) = @_;
	my $f = "$self->{home}/judgments.tsv";
	my $new = !-s $f;
	open my $fh, '>>:raw', $f or die "$f: $!\n";
	print $fh join("\t", qw(id relevant reviewed_as date)), "\n" if $new;
	my $today = strftime '%Y-%m-%d', localtime;
	for my $r (@$rows) {
		die "bad id '$r->{id}'\n" if $r->{id} =~ /[\t\n]/;
		print $fh join("\t", $r->{id}, $r->{relevant} ? 1 : 0, $r->{reviewed_as}, $today), "\n";
	}
	close $fh;
	return scalar @$rows;
}

1;
