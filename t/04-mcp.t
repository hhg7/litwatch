use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use FindBin qw($Bin);
use IPC::Open3;
use Symbol qw(gensym);
use JSON::PP;

# Drives bin/litwatch-mcp exactly as an MCP client does: JSON-RPC lines on
# stdin, one JSON-RPC line per request on stdout, logs on stderr.
my $home = tempdir(CLEANUP => 1);
copy("$Bin/../interests.example.json", "$home/interests.json") or die $!;
local $ENV{LITWATCH_HOME}     = $home;
local $ENV{LITWATCH_FIXTURES} = "$Bin/fixtures";

my $err = gensym;
my $pid = open3(my $in, my $out, $err, $^X, "$Bin/../bin/litwatch-mcp");
my $json = JSON::PP->new->utf8->canonical;
my $next_id = 0;
sub rpc {
	my ($method, $params) = @_;
	my $id = ++$next_id;
	print $in $json->encode({ jsonrpc => '2.0', id => $id, method => $method, params => $params // {} }), "\n";
	$in->flush;
	my $line = <$out>;
	my $msg = eval { $json->decode($line) } or BAIL_OUT("stdout line is not JSON: $line");
	is $msg->{id}, $id, "$method: reply id matches";
	return $msg;
}

my $init = rpc(initialize => { protocolVersion => '2025-06-18', capabilities => {}, clientInfo => { name => 'test', version => '0' } });
is $init->{result}{protocolVersion}, '2025-06-18', 'client protocol version echoed';
print $in $json->encode({ jsonrpc => '2.0', method => 'notifications/initialized' }), "\n";

my $tools = rpc('tools/list')->{result}{tools};
is_deeply [ sort map { $_->{name} } @$tools ],
	[qw(evaluation_report record_judgments sample_for_review search_literature show_interests)], 'five tools';

my $search = rpc('tools/call', { name => 'search_literature', arguments => { days => 7 } })->{result};
ok !$search->{isError}, 'search succeeded';
my $text = $search->{content}[0]{text};
like $text, qr/id: pmid:90000001/, 'methylation paper is a hit';
like $text, qr/id: pmid:90000002/, 'ubiquitin paper is a hit';
unlike $text, qr/pmid:90000003/, 'statin paper is not';

my $j = rpc('tools/call', { name => 'record_judgments',
	arguments => { relevant => ['pmid:90000001', 'pmid:90000002'], irrelevant => ['arxiv:2612.00001', 'pmid:90000003'] } })->{result};
like $j->{content}[0]{text}, qr/Recorded 4 judgments/, 'judgments recorded';

my $bad = rpc('tools/call', { name => 'record_judgments', arguments => { relevant => ['pmid:1'] } })->{result};
ok $bad->{isError}, 'unknown id alone is an error';

my $ev = rpc('tools/call', { name => 'evaluation_report', arguments => { plot => $ENV{LITWATCH_PLOT_TEST} ? JSON::PP::true : JSON::PP::false } })->{result};
like $ev->{content}[0]{text}, qr/actual relevant\s+2 \(TP\)/, 'evaluation report has the confusion matrix';
if ($ENV{LITWATCH_PLOT_TEST}) {
	is $ev->{content}[1]{type}, 'image', 'figure returned as MCP image content';
	is $ev->{content}[1]{mimeType}, 'image/png', 'as PNG';
}

is rpc('nope')->{error}{code}, -32601, 'unknown method: JSON-RPC method-not-found';

close $in;
waitpid $pid, 0;
is $? >> 8, 0, 'server exits cleanly at end of input';
done_testing;
