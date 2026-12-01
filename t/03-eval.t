use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin qw($Bin);
use lib "$Bin/../lib";
use JSON::PP;
use LitWatch::Store;
use LitWatch::Eval qw(evaluate format_report plot_report);

# A store whose confusion matrix is known by construction:
#   relevant & scored high   -> TP: r1 r2 r3
#   irrelevant & scored high -> FP: i1
#   relevant & scored low    -> FN: r4 (sample)
#   irrelevant & scored low  -> TN: i2 i3 (sample), i4 i5 (unjudged)
my $home = tempdir(CLEANUP => 1);
my $store = LitWatch::Store->new(home => $home);
open my $fh, '>', "$home/interests.json" or die;
print $fh encode_json({ threshold => 2, topics => [ { name => 'm', terms => { methylation => 1 } } ] });
close $fh;
my %t = (hi => 'methylation', lo => 'other');
$store->add_papers([ map { { id => $_->[0], title => $t{ $_->[1] }, abstract => '' } }
	[r1 => 'hi'], [r2 => 'hi'], [r3 => 'hi'], [i1 => 'hi'], [r4 => 'lo'], [i2 => 'lo'], [i3 => 'lo'], [i4 => 'lo'], [i5 => 'lo'] ]);
$store->add_judgments([
	(map { { id => $_, relevant => 1, reviewed_as => 'hit' } } qw(r1 r2 r3)),
	{ id => 'i1', relevant => 1, reviewed_as => 'hit' },    # a mistake, corrected on the next line
	{ id => 'i1', relevant => 0, reviewed_as => 'hit' },
	{ id => 'r4', relevant => 1, reviewed_as => 'sample' },
	(map { { id => $_, relevant => 0, reviewed_as => 'sample' } } qw(i2 i3)),
]);

my $r = evaluate($store);
is_deeply $r->{cm}, { TP => 3, FP => 1, FN => 1, TN => 2 }, 'confusion matrix; the later judgment of i1 wins';
is $r->{precision}, 0.75, 'precision 3/4';
is $r->{recall},    0.75, 'recall 3/4';
is sprintf('%.3f', $r->{f1}), '0.750', 'F1';

# R 4.x: binom.test(3, 4)$conf.int = 0.1941204 0.9936905 (Clopper-Pearson).
is sprintf('%.7f', $r->{precision_ci}[0]), '0.1941204', 'exact CI lower bound matches R';
is sprintf('%.7f', $r->{precision_ci}[1]), '0.9936905', 'exact CI upper bound matches R';

# Weighted recall: 4 papers above threshold, all judged (weight 1): TP_w = 3.
# 5 below, 3 sampled with 1 relevant: FN_w = 1 * 5/3. Recall = 3 / (3 + 5/3).
is sprintf('%.4f', $r->{recall_weighted}), sprintf('%.4f', 3 / (3 + 5 / 3)), 'sampling-weighted recall';
ok $r->{roc}{auc} > 0.5, 'ROC computed';
like format_report($r), qr/precision   75\.0% \(95% CI 19\.4-99\.4%\)/, 'report text';

SKIP: {
	skip 'set LITWATCH_PLOT_TEST=1 to run python/matplotlib', 1 unless $ENV{LITWATCH_PLOT_TEST};
	my $png = plot_report($r, "$home/cm.png");
	ok -s $png, 'figure written';
}
done_testing;
