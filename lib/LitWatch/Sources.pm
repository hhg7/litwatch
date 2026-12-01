package LitWatch::Sources;
# Fetches recent papers from PubMed, arXiv and bioRxiv/medRxiv and returns them
# as plain hashes: { id, source, title, abstract, journal, date, url, doi }.
#
# Provenance of the request formats and limits:
#   PubMed: NCBI E-utilities, esearch and efetch, "Entrez Programming Utilities
#     Help" (https://www.ncbi.nlm.nih.gov/books/NBK25499/). NCBI allows 3
#     requests/s without an API key and 10/s with one, and asks every caller to
#     send tool= and email=.
#   arXiv: the arXiv API User's Manual (https://info.arxiv.org/help/api/user-manual.html),
#     Atom 1.0 responses; the terms of use ask for 3 s between calls.
#   bioRxiv/medRxiv: https://api.biorxiv.org/ "details" endpoint,
#     /details/{server}/{from}/{to}/{cursor}/json, 100 records per page.
#
# The XML is parsed with regexes, not XML::LibXML, so the server needs nothing
# outside core Perl. That is safe here only because these three APIs emit a
# fixed, flat element layout; it is not a general XML parser.
use strict;
use warnings;
use HTTP::Tiny;
use Encode ();
use JSON::PP ();
use POSIX qw(strftime);
use Time::Local qw(timegm);
use Exporter 'import';
our @EXPORT_OK = qw(fetch_all);

my $JSON = JSON::PP->new->utf8;

my $EUTILS = 'https://eutils.ncbi.nlm.nih.gov/entrez/eutils';

# PubMed ids are sent to efetch in batches of this many. NCBI recommends POST
# above about 200 ids, so 200 keeps every request a GET.
use constant EFETCH_BATCH => 200;

# bioRxiv's details endpoint returns at most 100 records per page (API docs).
use constant BIORXIV_PAGE => 100;

# Seconds to sleep between requests to one service:
#   0.34 s keeps PubMed under its 3 requests/s keyless limit; with an API key
#   (NCBI_API_KEY) 0.11 s keeps it under 10/s. 3 s is arXiv's stated courtesy delay.
use constant { PUBMED_DELAY => 0.34, PUBMED_DELAY_KEY => 0.11, ARXIV_DELAY => 3 };

# HTTP timeout, seconds. bioRxiv pages are the slowest response; 60 s has been
# generous for them, but this is a guess, not a measurement.
use constant HTTP_TIMEOUT => 60;

sub _sleep { select undef, undef, undef, $_[0] }

# GET a URL and return the body, or die. Uses HTTP::Tiny when it has TLS
# (IO::Socket::SSL + Net::SSLeay); otherwise falls back to curl, which most
# systems have, run without a shell so the URL is never interpreted.
# With LITWATCH_FIXTURES set it reads canned responses instead (tests only).
sub http_get {
	my ($url) = @_;
	if (my $dir = $ENV{LITWATCH_FIXTURES}) {
		my $file = $url =~ m{/esearch\.fcgi} ? 'pubmed.esearch.json'
		         : $url =~ m{/efetch\.fcgi}  ? 'pubmed.efetch.xml'
		         : $url =~ m{arxiv\.org}     ? 'arxiv.atom'
		         : $url =~ m{api\.biorxiv\.org/details/\w+/[\d-]+/[\d-]+/0/} ? 'biorxiv.json'
		         : $url =~ m{api\.biorxiv\.org}                               ? 'biorxiv.empty.json'
		         : die "no fixture for $url\n";
		open my $fh, '<:raw', "$dir/$file" or die "$dir/$file: $!\n";
		local $/;
		my $body = <$fh>;
		my $today = strftime '%Y-%m-%d', gmtime;
		$body =~ s/\@TODAY\@/$today/g;    # see t/fixtures/README
		return $body;
	}
	if (HTTP::Tiny->can_ssl) {
		my $r = HTTP::Tiny->new(timeout => HTTP_TIMEOUT, agent => 'litwatch/0.1 ')->get($url);
		die "GET $url: $r->{status} $r->{reason}\n" unless $r->{success};
		return $r->{content};
	}
	open my $fh, '-|', 'curl', '-fsSL', '--max-time', HTTP_TIMEOUT, '-A', 'litwatch/0.1', $url
		or die "curl: $!\n";
	local $/;
	my $body = <$fh>;
	close $fh or die "GET $url failed (curl exit " . ($? >> 8) . ")\n";
	return $body;
}

sub _uri_escape {
	my ($s) = @_;
	$s =~ s/([^A-Za-z0-9\-._~])/sprintf '%%%02X', ord $1/ge;
	return $s;
}

sub _text {    # XML fragment -> plain text
	my ($s) = @_;
	return '' unless defined $s;
	$s =~ s/<[^>]+>//g;
	$s =~ s/&lt;/</g; $s =~ s/&gt;/>/g; $s =~ s/&quot;/"/g; $s =~ s/&apos;/'/g;
	$s =~ s/&#x([0-9a-fA-F]+);/chr hex $1/ge;
	$s =~ s/&#(\d+);/chr $1/ge;
	$s =~ s/&amp;/&/g;    # last, so "&amp;lt;" becomes "&lt;", not "<"
	$s =~ s/\s+/ /g;
	$s =~ s/^ | $//g;
	return $s;
}

my %MONTH = (Jan => 1, Feb => 2, Mar => 3, Apr => 4, May => 5, Jun => 6,
             Jul => 7, Aug => 8, Sep => 9, Oct => 10, Nov => 11, Dec => 12);

sub parse_pubmed_xml {
	my ($xml) = @_;
	$xml = Encode::decode('UTF-8', $xml);    # efetch returns UTF-8 bytes; keep characters from here on
	my @papers;
	while ($xml =~ m{<PubmedArticle>(.*?)</PubmedArticle>}gs) {
		my $a = $1;
		my ($pmid) = $a =~ m{<PMID[^>]*>(\d+)</PMID>} or next;
		my ($title) = $a =~ m{<ArticleTitle[^>]*>(.*?)</ArticleTitle>}s;
		my @abs;
		while ($a =~ m{<AbstractText([^>]*)>(.*?)</AbstractText>}gs) {
			my ($attr, $body) = ($1, $2);
			my ($label) = $attr =~ /Label="([^"]+)"/;
			push @abs, ($label ? "$label: " : '') . _text($body);
		}
		my ($journal) = $a =~ m{<Journal>.*?<Title>(.*?)</Title>}s;
		my $date = '';
		if ($a =~ m{<ArticleDate[^>]*>\s*<Year>(\d+)</Year>\s*<Month>(\d+)</Month>\s*<Day>(\d+)</Day>}s) {
			$date = sprintf '%04d-%02d-%02d', $1, $2, $3;
		} elsif (my ($y, $m) = $a =~ m{<PubDate>\s*<Year>(\d+)</Year>(?:\s*<Month>(\w+)</Month>)?}s) {
			$m //= 1;    # no Month: PubMed gives the year alone, so January stands in
			$m = $MONTH{$m} // 1 unless $m =~ /^\d+$/;
			$date = sprintf '%04d-%02d', $y, $m;
		}
		my ($doi) = $a =~ m{<ELocationID EIdType="doi"[^>]*>(.*?)</ELocationID>};
		($doi) = $a =~ m{<ArticleId IdType="doi">(.*?)</ArticleId>} unless $doi;
		push @papers, {
			id       => "pmid:$pmid",
			source   => 'pubmed',
			title    => _text($title),
			abstract => join(' ', @abs),
			journal  => _text($journal),
			date     => $date,
			doi      => $doi ? lc _text($doi) : undef,
			url      => "https://pubmed.ncbi.nlm.nih.gov/$pmid/",
		};
	}
	return \@papers;
}

sub fetch_pubmed {
	my ($cfg, $days, $log) = @_;
	my $src = $cfg->{sources}{pubmed} // {};
	my $key = $ENV{NCBI_API_KEY};
	my $delay = $key ? PUBMED_DELAY_KEY : PUBMED_DELAY;
	my $common = 'tool=litwatch&email=' . _uri_escape($cfg->{email} // '') . ($key ? '&api_key=' . _uri_escape($key) : '');
	my %ids;
	for my $t (@{ $cfg->{topics} }) {
		my $q = $t->{pubmed_query} or next;
		my $url = "$EUTILS/esearch.fcgi?db=pubmed&retmode=json&datetype=edat&reldate=$days"
		        . '&retmax=' . ($src->{max_per_query} // 100) . '&term=' . _uri_escape($q) . "&$common";
		my $r = $JSON->decode(http_get($url));
		$ids{$_} = 1 for @{ $r->{esearchresult}{idlist} // [] };
		$log->("pubmed: '$t->{name}' -> " . scalar(@{ $r->{esearchresult}{idlist} // [] }) . ' ids');
		_sleep($delay);
	}
	my @ids = sort { $a <=> $b } keys %ids;
	my @papers;
	while (my @batch = splice @ids, 0, EFETCH_BATCH) {
		my $url = "$EUTILS/efetch.fcgi?db=pubmed&retmode=xml&id=" . join(',', @batch) . "&$common";
		push @papers, @{ parse_pubmed_xml(http_get($url)) };
		_sleep($delay);
	}
	return \@papers;
}

sub parse_arxiv_atom {
	my ($xml, $since) = @_;    # $since: 'YYYY-MM-DD'; older entries are dropped
	$xml = Encode::decode('UTF-8', $xml);
	my @papers;
	while ($xml =~ m{<entry>(.*?)</entry>}gs) {
		my $e = $1;
		my ($abs_url) = $e =~ m{<id>\s*(\S+?)\s*</id>} or next;
		my ($arxiv_id) = $abs_url =~ m{abs/(.+?)(?:v\d+)?$} or next;
		my ($date) = $e =~ m{<published>(\d{4}-\d\d-\d\d)};
		next if $since && $date && $date lt $since;
		my ($title)   = $e =~ m{<title[^>]*>(.*?)</title>}s;
		my ($summary) = $e =~ m{<summary[^>]*>(.*?)</summary>}s;
		my ($cat)     = $e =~ m{<arxiv:primary_category[^>]*term="([^"]+)"};
		my ($doi)     = $e =~ m{<arxiv:doi[^>]*>(.*?)</arxiv:doi>};
		push @papers, {
			id       => "arxiv:$arxiv_id",
			source   => 'arxiv',
			title    => _text($title),
			abstract => _text($summary),
			journal  => 'arXiv' . ($cat ? " [$cat]" : ''),
			date     => $date // '',
			doi      => $doi ? lc _text($doi) : undef,
			url      => "https://arxiv.org/abs/$arxiv_id",
		};
	}
	return \@papers;
}

sub fetch_arxiv {
	my ($cfg, $days, $log) = @_;
	my $src = $cfg->{sources}{arxiv} // {};
	my @cats = @{ $src->{categories} // [] } or return [];
	my $q = join '+OR+', map { 'cat:' . _uri_escape($_) } @cats;
	my $url = "https://export.arxiv.org/api/query?search_query=$q&sortBy=submittedDate&sortOrder=descending"
	        . '&start=0&max_results=' . ($src->{max_results} // 200);
	my $papers = parse_arxiv_atom(http_get($url), _days_ago($days));
	$log->('arxiv: ' . scalar(@$papers) . ' entries');
	_sleep(ARXIV_DELAY) unless $ENV{LITWATCH_FIXTURES};
	return $papers;
}

sub parse_biorxiv_json {
	my ($json, $server, $want) = @_;    # $want: { lowercased category => 1 }, or undef for all
	my $r = $JSON->decode($json);
	my @papers;
	for my $c (@{ $r->{collection} // [] }) {
		next if $want && !$want->{ lc($c->{category} // '') };
		push @papers, {
			id       => "doi:" . lc $c->{doi},
			source   => $server,
			title    => _text($c->{title}),
			abstract => _text($c->{abstract}),
			journal  => "$server [" . ($c->{category} // '') . ']',
			date     => $c->{date} // '',
			doi      => lc $c->{doi},
			url      => "https://www.$server.org/content/$c->{doi}v" . ($c->{version} // 1),
		};
	}
	my $total = $r->{messages}[0]{total} // 0;
	return (\@papers, $total);
}

sub fetch_biorxiv {
	my ($cfg, $days, $log) = @_;
	my $src = $cfg->{sources}{biorxiv} // {};
	my @papers;
	for my $server (@{ $src->{servers} // ['biorxiv'] }) {
		my @cats = @{ $src->{categories}{$server} // [] };
		my $want = @cats ? { map { lc($_) => 1 } @cats } : undef;
		my ($from, $to) = (_days_ago($days), _days_ago(0));
		my $max_pages = $src->{max_pages} // 30;    # 30 pages = 3000 records, about two weeks of bioRxiv
		my $n = 0;
		for (my ($cursor, $page) = (0, 0); $page < $max_pages; $cursor += BIORXIV_PAGE, $page++) {
			my ($batch, $total) = parse_biorxiv_json(
				http_get("https://api.biorxiv.org/details/$server/$from/$to/$cursor/json"), $server, $want);
			push @papers, @$batch;
			$n += @$batch;
			last if $cursor + BIORXIV_PAGE >= $total;
		}
		$log->("$server: $n entries in the chosen categories");
	}
	return \@papers;
}

sub _days_ago {
	my ($d) = @_;
	return strftime '%Y-%m-%d', gmtime(time - 86400 * $d);
}

# Fetches every enabled source and removes duplicates: the same preprint can
# reach us from bioRxiv and PubMed, so a DOI already seen drops the later copy.
# A failed source is logged and skipped, so one outage does not blank the report.
sub fetch_all {
	my ($cfg, %opt) = @_;
	my $days = $opt{days} // $cfg->{days} // 7;
	my $log  = $opt{log}  // sub { print STDERR "$_[0]\n" };
	my %only = map { $_ => 1 } @{ $opt{sources} // [] };
	my (@all, %seen, @errors);
	for my $s (['pubmed', \&fetch_pubmed], ['arxiv', \&fetch_arxiv], ['biorxiv', \&fetch_biorxiv]) {
		my ($name, $fn) = @$s;
		next if %only && !$only{$name};
		next unless ($cfg->{sources}{$name} // {})->{enabled};
		my $got = eval { $fn->($cfg, $days, $log) };
		if (!$got) { push @errors, "$name: $@"; $log->("$name failed: $@"); next }
		for my $p (@$got) {
			my $k = $p->{doi} ? "doi:$p->{doi}" : $p->{id};
			next if $seen{$k} || $seen{ $p->{id} };
			$seen{$k} = $seen{ $p->{id} } = 1;
			push @all, $p;
		}
	}
	return (\@all, \@errors);
}

1;
