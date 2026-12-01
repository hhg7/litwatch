use strict;
use warnings;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use LitWatch::Score qw(compile_profile score_paper);

my $p = compile_profile({
	threshold => 4,
	topics => [
		{ name => 'meth', weight => 1,   terms => { 'DMR' => 3, 'methylat*' => 1, 'whole-genome bisulfite' => 2 } },
		{ name => 'ptm',  weight => 0.5, terms => { 'ubiquitin*' => 2 } },
	],
	exclude_terms => { 'riboswitch*' => 2 },
});

my $s = score_paper($p, { title => 'DMR calling', abstract => '' });
is $s->{score}, 6, 'title match counts double (3 x 2)';

$s = score_paper($p, { title => 'x', abstract => 'the dmr gene' });
is $s->{score}, 0, 'all-caps term is case-sensitive: "dmr" does not match DMR';

$s = score_paper($p, { title => 'x', abstract => 'DMRs and DMR' });
is $s->{score}, 3, 'a term counts once per paper, and \b keeps DMRs from matching DMR twice';

$s = score_paper($p, { title => 'x', abstract => 'Methylation, methylated' });
is $s->{score}, 1, 'wildcard is case-insensitive and counted once';

$s = score_paper($p, { title => 'x', abstract => 'whole genome bisulfite data' });
is $s->{score}, 2, 'space in text matches hyphen in term';

$s = score_paper($p, { title => 'Ubiquitination', abstract => '' });
is $s->{score}, 2, 'topic weight 0.5 applies to the title-doubled 2';
is_deeply $s->{matches}, { ptm => ['ubiquitin*'] }, 'matches name the topic and term';

$s = score_paper($p, { title => 'DMR near a riboswitch', abstract => '' });
is $s->{score}, 4, 'exclusion subtracts its weight';
is_deeply $s->{excluded}, ['riboswitch*'], 'and is reported';

done_testing;
