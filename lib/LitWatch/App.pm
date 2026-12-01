package LitWatch::App;
# The operations behind both front ends, the MCP server (bin/litwatch-mcp) and
# the command line (bin/litwatch). Each returns { text => ..., image => png path }
# so the front ends only format.
use strict;
use warnings;
use List::Util qw(shuffle);
use POSIX ();
use LitWatch::Store;
use LitWatch::Score qw(compile_profile score_paper);
use LitWatch::Sources qw(fetch_all);
use LitWatch::Eval qw(evaluate format_report plot_report);
use Exporter 'import';
our @EXPORT_OK = qw(search sample_for_review record_judgments evaluation_report show_interests);

sub _store { LitWatch::Store->new }

sub _describe {
	my ($i, $p, $s) = @_;
	my $why = join '; ', map { "$_ (" . join(', ', @{ $s->{matches}{$_} }) . ')' } sort keys %{ $s->{matches} };
	$why .= '; minus: ' . join(', ', @{ $s->{excluded} }) if @{ $s->{excluded} };
	return sprintf "%d. [%.1f] %s\n   %s | %s | id: %s | %s\n   why: %s",
		$i, $s->{score}, $p->{title}, $p->{journal} // '', $p->{date} // '', $p->{id}, $p->{url}, $why || 'none';
}

# Fetches the last `days` days from every enabled source, stores them, and
# returns the unjudged papers at or above threshold, best first.
#   refresh => 0 ranks the papers already stored (first seen within `days`)
#   instead of fetching, for a quick re-look without hitting the APIs.
sub search {
	my (%a) = @_;
	my $store   = _store();
	my $cfg     = $store->config;
	my $profile = compile_profile($cfg);
	my $days    = $a{days} // $cfg->{days} // 7;
	my $limit   = $a{limit} // 15;
	my ($papers, $errors, $n_new) = ([], [], 0);
	if ($a{refresh} // 1) {
		($papers, $errors) = fetch_all($cfg, days => $days, sources => $a{sources}, log => $a{log});
		$n_new = $store->add_papers($papers);
	} else {
		my $cut = POSIX::strftime('%Y-%m-%d', localtime(time - 86400 * $days));
		$papers = [ grep { ($_->{first_seen} // '') ge $cut } values %{ $store->papers } ];
	}
	my $judged = $store->judgments;
	my @hits = sort { $b->[1]{score} <=> $a->[1]{score} || $a->[0]{id} cmp $b->[0]{id} }
	           grep { $_->[1]{score} >= $cfg->{threshold} && ($a{include_judged} || !$judged->{ $_->[0]{id} }) }
	           map  { [ $_, score_paper($profile, $_) ] } @$papers;
	my @out = (sprintf "%d papers from the last %d days (%d new); %d at or above threshold %s; showing %d.",
		scalar @$papers, $days, $n_new, scalar @hits, $cfg->{threshold}, ($limit < @hits ? $limit : scalar @hits));
	my $i = 0;
	push @out, '', _describe(++$i, @$_) for grep { defined } @hits[ 0 .. $limit - 1 ];
	push @out, '', 'Source errors:', map { "  $_" } @$errors if @$errors;
	push @out, '', 'Say which of these were useful (record_judgments, or litwatch judge) to keep the confusion matrix current.' if @hits;
	return { text => join "\n", @out };
}

# Draws n unjudged papers BELOW threshold at random. Judging all of them is what
# lets LitWatch::Eval estimate recall: without it, missed papers are invisible.
sub sample_for_review {
	my (%a) = @_;
	my $n       = $a{n} // 5;
	my $store   = _store();
	my $cfg     = $store->config;
	my $profile = compile_profile($cfg);
	my $judged  = $store->judgments;
	my @pool = grep { !$judged->{ $_->[0]{id} } && $_->[1]{score} < $cfg->{threshold} }
	           map  { [ $_, score_paper($profile, $_) ] } values %{ $store->papers };
	@pool = (shuffle @pool)[ 0 .. ($n < @pool ? $n : @pool) - 1 ];
	my $i = 0;
	return { text => join "\n", sprintf('%d random paper%s from below the threshold. Judge every one, relevant or not;'
		. ' skipping the dull ones would bias the recall estimate.', scalar @pool, @pool == 1 ? '' : 's'),
		map { ('', _describe(++$i, @$_)) } @pool };
}

# relevant => [ids], irrelevant => [ids]. Each judgment is tagged 'hit' or
# 'sample' by the paper's score against the current threshold.
sub record_judgments {
	my (%a) = @_;
	my $store   = _store();
	my $cfg     = $store->config;
	my $profile = compile_profile($cfg);
	my $papers  = $store->papers;
	my (@rows, @unknown);
	for my $pair ([ 1, $a{relevant} ], [ 0, $a{irrelevant} ]) {
		for my $id (@{ $pair->[1] // [] }) {
			my $p = $papers->{$id} or do { push @unknown, $id; next };
			my $s = score_paper($profile, $p)->{score};
			push @rows, { id => $id, relevant => $pair->[0], reviewed_as => $s >= $cfg->{threshold} ? 'hit' : 'sample' };
		}
	}
	my $n = $store->add_judgments(\@rows);
	my $text = "Recorded $n judgment" . ($n == 1 ? '' : 's') . '.';
	$text .= ' Unknown ids (not in the store): ' . join(', ', @unknown) if @unknown;
	return { text => $text, is_error => (@unknown && !$n) };
}

sub evaluation_report {
	my (%a) = @_;
	my $store = _store();
	my $r = evaluate($store);
	my %out = (text => format_report($r));
	if (($a{plot} // 1) && $r->{n_judged}) {
		$out{image} = plot_report($r, $a{output_file} // $store->home . '/confusion_matrix.png');
		$out{text} .= "\n\nFigure: $out{image}";
	}
	return \%out;
}

sub show_interests {
	my $cfg = _store()->config;
	my @l = ("Threshold: $cfg->{threshold}; window: " . ($cfg->{days} // 7) . ' days');
	for my $t (@{ $cfg->{topics} }) {
		push @l, sprintf "- %s (weight %s): %s", $t->{name}, $t->{weight} // 1,
			join ', ', map { "$_=$t->{terms}{$_}" } sort keys %{ $t->{terms} };
	}
	push @l, 'Excluded: ' . join ', ', map { "$_=-$cfg->{exclude_terms}{$_}" } sort keys %{ $cfg->{exclude_terms} }
		if %{ $cfg->{exclude_terms} // {} };
	return { text => join "\n", @l };
}

1;
