use strict;
use warnings;
use utf8;
use Test::More;
use FindBin qw($Bin);
use lib "$Bin/../lib";
use LitWatch::Sources qw(fetch_all);

$ENV{LITWATCH_FIXTURES} = "$Bin/fixtures";    # offline: see t/fixtures/README

my $cfg = {
	email   => 'test@example.org',
	topics  => [ { name => 't', pubmed_query => 'x', terms => {} } ],
	sources => {
		pubmed  => { enabled => 1 },
		arxiv   => { enabled => 1, categories => ['q-bio.BM'] },
		biorxiv => { enabled => 1, servers => ['biorxiv'], categories => { biorxiv => ['bioinformatics', 'genomics'] } },
	},
};
my ($papers, $errors) = fetch_all($cfg, days => 7, log => sub { });
is_deeply $errors, [], 'no source errors';
my %by = map { $_->{id} => $_ } @$papers;

my $p1 = $by{'pmid:90000001'};
ok $p1, 'PubMed record parsed';
like $p1->{abstract}, qr/^BACKGROUND: DMR detection/, 'abstract section labels kept';
like $p1->{abstract}, qr/five tools & report a Perl implementation; café/, 'entities decoded, inline tags stripped, UTF-8 kept';
is $p1->{date}, '2026-11-28', 'ArticleDate preferred';
is $p1->{doi}, '10.9999/fixture.0001', 'DOI from ELocationID, lowercased';
is $by{'pmid:90000003'}{date}, '2026-01', 'PubDate with year only';

ok $by{'arxiv:2612.00001'}, 'arXiv id without version';
is $by{'arxiv:2612.00001'}{title}, 'Free energy perturbation for ubiquitin binding', 'whitespace collapsed';
ok !$by{'arxiv:2612.00002'}, 'arXiv entry outside the window dropped';

ok $by{'doi:10.1101/2026.12.010001'}, 'bioRxiv record in a chosen category';
ok !$by{'doi:10.1101/2026.12.010002'}, 'bioRxiv record in another category dropped';
ok !grep({ $_->{title} =~ /Duplicate/ } @$papers), 'bioRxiv copy of a PubMed DOI deduplicated';
is scalar @$papers, 5, 'five papers in all';

done_testing;
