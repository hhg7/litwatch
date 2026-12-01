# LitWatch

An MCP server, written in Perl, that watches PubMed, arXiv, bioRxiv, and medRxiv
for new papers matching your research interests. It also measures how good its
own hits are with a confusion matrix.

The score is deliberately simple and explainable: weighted terms per topic,
counted double in the title. Every hit says which terms matched. You judge the
hits ("useful" or "not useful"), and `evaluation_report` turns those judgments
into a confusion matrix with exact confidence intervals, a Fisher test, and a ROC
curve (via [Stats::LikeR](https://metacpan.org/pod/Stats::LikeR)), and draws it
(via [Matplotlib::Simple](https://metacpan.org/pod/Matplotlib::Simple)).

## Why a confusion matrix needs random samples

If you only judge the papers LitWatch shows you, recall is 100% by
construction, because you never see what it missed. `sample_for_review` draws
random papers from *below* the threshold. When you judge every one of them,
`evaluation_report` weights each stratum by its size and gives an honest
estimate of recall (the "sampling-weighted" line).

Because evaluation re-scores every judged paper with the *current*
`interests.json`, changing a weight and re-running the report works as a
regression test of that change.

## Install

```sh
cpanm Stats::LikeR Matplotlib::Simple      # Python 3 + matplotlib >= 3.5 for the figure
mkdir -p ~/.litwatch
cp interests.example.json ~/.litwatch/interests.json   # then edit topics and weights
prove -l t/                                 # offline tests; LITWATCH_PLOT_TEST=1 also draws
```

HTTPS uses HTTP::Tiny when IO::Socket::SSL is installed, and `curl` otherwise.
An NCBI API key (`export NCBI_API_KEY=...`) raises PubMed's rate limit from 3 to
10 requests per second.

## Connect it to Claude

Claude Code:

```sh
claude mcp add litwatch -- perl /path/to/litwatch/bin/litwatch-mcp
```

Claude Desktop (`claude_desktop_config.json`):

```json
{ "mcpServers": { "litwatch": {
    "command": "perl",
    "args": ["/path/to/litwatch/bin/litwatch-mcp"],
    "env": { "PERL5LIB": "/path/to/perl5/lib/perl5" } } } }
```

Then ask: *"What's new in my field this week?"*, *"1 and 3 were useful, the rest
weren't"*, *"Give me 5 random misses to check"*, *"How accurate is LitWatch?"*

## Tools

| tool | what it does |
|---|---|
| `search_literature` | fetch, store, and score; returns the unjudged hits with the reasons they matched |
| `sample_for_review` | random below-threshold papers, used to estimate false negatives |
| `record_judgments` | your relevant/irrelevant verdicts, appended to `judgments.tsv` |
| `evaluation_report` | confusion matrix, precision/recall/F1/MCC with exact CIs, Fisher test, ROC AUC with DeLong CI, Youden-optimal threshold, and a PNG |
| `show_interests` | the topics, weights, exclusions, and threshold in use |

## Command line (cron-friendly)

```sh
bin/litwatch search --days 7
bin/litwatch sample --n 10
bin/litwatch judge --yes pmid:41234567 arxiv:2511.01234 --no doi:10.1101/2025.11.20.123456
bin/litwatch eval -o ~/blog/litwatch_confusion.png
```

## Files (in `$LITWATCH_HOME`, default `~/.litwatch`)

- `interests.json`: your profile (see `interests.example.json`)
- `papers.jsonl`: every paper fetched, kept so that old papers can be re-scored
- `judgments.tsv`: your verdicts; append-only, and the later line wins
- `confusion_matrix.png`: the latest figure
