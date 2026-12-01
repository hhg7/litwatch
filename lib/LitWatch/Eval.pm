package LitWatch::Eval;
# How good are LitWatch's hits? Scores every paper the user has judged with the
# CURRENT interests.json, so editing a weight and re-running this is a regression
# test of the edit, then builds the confusion matrix and its statistics with
# Stats::LikeR and draws it with Matplotlib::Simple.
#
# Rows of the confusion matrix are the user's judgment (truth), columns are
# LitWatch's call (score >= threshold), as in R's caret::confusionMatrix.
use strict;
use warnings;
use Stats::LikeR qw(binom_test fisher_test roc);
use Matplotlib::Simple qw(plt);
use LitWatch::Score qw(compile_profile score_paper);
use Exporter 'import';
our @EXPORT_OK = qw(evaluate format_report plot_report);

sub evaluate {
	my ($store) = @_;
	my $cfg     = $store->config;
	my $profile = compile_profile($cfg);
	my $thr     = $cfg->{threshold};
	my $papers  = $store->papers;
	my $judged  = $store->judgments;

	my (%cm, @scores, @labels, $n_above, $n_below, $n_below_sampled, $fn_sampled);
	$cm{$_} = 0 for qw(TP FP FN TN);
	$n_below_sampled = $fn_sampled = 0;
	for my $id (keys %$papers) {
		my $s    = score_paper($profile, $papers->{$id})->{score};
		my $pred = $s >= $thr ? 1 : 0;
		$pred ? $n_above++ : $n_below++;
		my $j = $judged->{$id} or next;
		my $truth = $j->{relevant} ? 1 : 0;
		$cm{ $truth ? ($pred ? 'TP' : 'FN') : ($pred ? 'FP' : 'TN') }++;
		push @scores, $s;
		push @labels, $truth;
		if (!$pred && ($j->{reviewed_as} // '') eq 'sample') {
			$n_below_sampled++;
			$fn_sampled++ if $truth;
		}
	}
	my ($tp, $fp, $fn, $tn) = @cm{qw(TP FP FN TN)};
	my %r = (
		threshold => $thr, cm => \%cm, n_judged => scalar(@labels),
		n_papers => scalar(keys %$papers), n_above => $n_above // 0, n_below => $n_below // 0,
	);
	my $div = sub { $_[1] ? $_[0] / $_[1] : undef };
	$r{precision}   = $div->($tp, $tp + $fp);
	$r{recall}      = $div->($tp, $tp + $fn);
	$r{specificity} = $div->($tn, $tn + $fp);
	$r{accuracy}    = $div->($tp + $tn, $tp + $fp + $fn + $tn);
	$r{f1}          = $div->(2 * $tp, 2 * $tp + $fp + $fn);
	my $mcc_den = sqrt(($tp + $fp) * ($tp + $fn) * ($tn + $fp) * ($tn + $fn));
	$r{mcc}         = $div->($tp * $tn - $fp * $fn, $mcc_den);

	# Exact (Clopper-Pearson) 95% intervals, as R's binom.test, because the
	# counts here are small: a few dozen judged papers in the first weeks.
	$r{precision_ci} = binom_test($tp, $tp + $fp)->{conf_int} if $tp + $fp;
	$r{recall_ci}    = binom_test($tp, $tp + $fn)->{conf_int} if $tp + $fn;

	# Is LitWatch's call associated with the user's at all? Fisher's exact test
	# needs every margin non-zero, or the odds ratio is undefined.
	if (($tp + $fn) && ($fp + $tn) && ($tp + $fp) && ($fn + $tn)) {
		my $f = fisher_test([ [ $tp, $fn ], [ $fp, $tn ] ]);
		$r{fisher} = { p_value => $f->{p_value}, odds_ratio => $f->{estimate}{'odds ratio'} };
	}

	# The threshold-free view: ROC from the raw scores, AUC with a DeLong CI, and
	# the cut-off that maximizes Youden's J, offered as a suggested threshold.
	if (grep($_, @labels) && grep(!$_, @labels)) {
		my $roc = roc(\@scores, \@labels);
		$r{roc} = { auc => $roc->{auc}, auc_ci => $roc->{auc_ci}, youden => $roc->{youden}, curve => $roc->{curve} };
	}

	# Recall measured only on the hits the user was shown is always 100%: a paper
	# below threshold is never judged unless something draws it for review. So
	# sample_for_review draws below-threshold papers at random, and here each
	# stratum is weighted by (stratum size / papers judged in it). This assumes
	# the 'sample' judgments are a simple random sample of the below-threshold
	# papers, which holds when every paper sample_for_review returns is judged.
	if ($n_below_sampled && ($tp + $fp)) {
		my $tp_w = $tp * $r{n_above} / ($tp + $fp);
		my $fn_w = $fn_sampled * $r{n_below} / $n_below_sampled;
		$r{recall_weighted} = $div->($tp_w, $tp_w + $fn_w);
		$r{n_below_sampled} = $n_below_sampled;
	}
	return \%r;
}

sub _pct { defined $_[0] ? sprintf('%.1f%%', 100 * $_[0]) : 'n/a' }
sub _ci  { $_[0] ? sprintf(' (95%% CI %.1f-%.1f%%)', 100 * $_[0][0], 100 * $_[0][1]) : '' }

sub format_report {
	my ($r) = @_;
	my $c = $r->{cm};
	my @l;
	push @l, "LitWatch evaluation: $r->{n_judged} judged papers of $r->{n_papers} stored; threshold $r->{threshold}";
	push @l, '';
	push @l, '                     predicted relevant   predicted irrelevant';
	push @l, sprintf '  actual relevant    %8d (TP)        %8d (FN)', $c->{TP}, $c->{FN};
	push @l, sprintf '  actual irrelevant  %8d (FP)        %8d (TN)', $c->{FP}, $c->{TN};
	push @l, '';
	push @l, 'precision   ' . _pct($r->{precision}) . _ci($r->{precision_ci});
	push @l, 'recall      ' . _pct($r->{recall}) . _ci($r->{recall_ci}) . '  (on judged papers only)';
	push @l, 'recall, sampling-weighted ' . _pct($r->{recall_weighted})
	       . " (from $r->{n_below_sampled} random below-threshold reviews)" if defined $r->{recall_weighted};
	push @l, 'specificity ' . _pct($r->{specificity});
	push @l, 'F1          ' . (defined $r->{f1}  ? sprintf('%.3f', $r->{f1})  : 'n/a');
	push @l, 'MCC         ' . (defined $r->{mcc} ? sprintf('%.3f', $r->{mcc}) : 'n/a');
	push @l, sprintf 'Fisher exact test: odds ratio %.2f, p = %.3g', $r->{fisher}{odds_ratio}, $r->{fisher}{p_value} if $r->{fisher};
	if (my $roc = $r->{roc}) {
		my $ci = $roc->{auc_ci};
		push @l, sprintf('ROC AUC %.3f', $roc->{auc})
		       . (($ci && $ci->[0] == $ci->[0]) ? sprintf(' (DeLong 95%% CI %.3f-%.3f)', @$ci) : '');    # NaN != NaN: CI undefined with one case in a class
		my $y = $roc->{youden};
		push @l, sprintf 'Youden-optimal threshold %s (sensitivity %.2f, specificity %.2f)',
			$y->{threshold}, $y->{sensitivity}, $y->{specificity};
	}
	push @l, '', 'Too few judgments to say much yet: judge more hits, and run sample_for_review so recall can be estimated.'
		if $r->{n_judged} < 30;    # 30: below this the exact CIs above are wider than +/-15 points
	return join "\n", @l;
}

# Writes a two-panel PNG: the confusion matrix and the ROC curve.
# Only fixed strings and numbers reach the plot: Matplotlib::Simple writes title
# and label options into a Python script, so paper titles (untrusted text from
# the web) must never be passed to it.
sub plot_report {
	my ($r, $file) = @_;
	my $c = $r->{cm};
	my %table = (
		relevant   => { relevant => $c->{TP}, irrelevant => $c->{FN} },
		irrelevant => { relevant => $c->{FP}, irrelevant => $c->{TN} },
	);
	my @plots = ({
		plot_type    => 'colored_table',
		data         => \%table,
		col_labels   => [ 'relevant', 'irrelevant' ],
		row_labels   => [ 'relevant', 'irrelevant' ],
		show_numbers => 1,
		cmap         => 'Blues',
		cblabel      => 'papers',
		set_title    => 'Confusion matrix (rows: my judgment, columns: LitWatch)',
	});
	if (my $roc = $r->{roc}) {
		my @pts = grep { $_->{threshold} == $_->{threshold} } @{ $roc->{curve} };    # drop NaN thresholds, keep +Inf
		push @plots, {
			plot_type => 'plot',
			data      => {
				LitWatch => [ [ map { 1 - $_->{specificity} } @pts ], [ map { $_->{sensitivity} } @pts ] ],
				chance   => [ [ 0, 1 ], [ 0, 1 ] ],
			},
			set_options => { LitWatch => 'color = "C0", linewidth = 2, marker = "o"', chance => 'color = "gray", linestyle = "--"' },
			title  => sprintf('ROC, AUC = %.3f', $roc->{auc}),
			xlabel => 'false positive rate',
			ylabel => 'true positive rate',
		};
	}
	plt(
		output_file  => $file,
		plots        => \@plots,
		ncols        => scalar @plots,
		set_figwidth => 6 * @plots,
		suptitle     => sprintf('LitWatch hits: %d judged papers, threshold %s', $r->{n_judged}, $r->{threshold}),
	);
	return $file;
}

1;
