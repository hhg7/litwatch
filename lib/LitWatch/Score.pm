package LitWatch::Score;
# Scores a paper's title and abstract against the topics in interests.json.
#
# The score is deliberately transparent rather than learned: every point can be
# traced to a term the user wrote, so a false positive is fixed by editing a
# weight, and the confusion matrix in LitWatch::Eval says whether the edit helped.
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(compile_profile score_paper);

# A title match counts this many times an abstract match: a term in the title is
# what the paper is about, a term in the abstract may be a passing mention.
# Chosen by hand, not fitted; LitWatch::Eval's ROC is the check on it.
use constant TITLE_MULTIPLIER => 2;

# Turns one user-written term into a regex.
#   "*" at a word end is a wildcard ("methylat*" matches methylation, methylated).
#   Spaces and hyphens match each other ("whole-genome" = "whole genome").
#   A term with no lowercase letter (DMR, WGBS, PTM) is matched case-sensitively,
#   so that "DMR" does not fire on "dmr" inside an unrelated gene symbol;
#   every other term is case-insensitive.
sub _term_regex {
	my ($term) = @_;
	my $case_sensitive = $term !~ /[a-z]/;
	my $re = join '[\s-]+', map {
		my $w = quotemeta $_;
		$w =~ s/\\\*/\\w*/g;
		$w
	} split /[\s-]+/, $term;
	$re = "\\b$re" if $term =~ /^\w/;
	$re = "$re\\b" if $term =~ /\w$/;
	return $case_sensitive ? qr/$re/ : qr/$re/i;
}

# Compiles the topics and exclusions of a config once, so scoring thousands of
# bioRxiv records does not rebuild the regexes for each.
sub compile_profile {
	my ($cfg) = @_;
	my @topics;
	for my $t (@{ $cfg->{topics} // [] }) {
		my @terms = map { [ $_, _term_regex($_), $t->{terms}{$_} ] } sort keys %{ $t->{terms} // {} };
		push @topics, { name => $t->{name}, weight => $t->{weight} // 1, terms => \@terms };
	}
	my @exclude = map { [ $_, _term_regex($_), $cfg->{exclude_terms}{$_} ] } sort keys %{ $cfg->{exclude_terms} // {} };
	return { topics => \@topics, exclude => \@exclude, threshold => $cfg->{threshold} };
}

# Returns { score => number, matches => { topic => [terms] }, excluded => [terms] }.
# Each term counts once per paper (presence, not frequency), so a long abstract
# that repeats "methylation" ten times does not outrank a short, on-point one.
sub score_paper {
	my ($profile, $paper) = @_;
	my $title    = $paper->{title}    // '';
	my $abstract = $paper->{abstract} // '';
	my ($score, %matches, @excluded) = (0);
	for my $t (@{ $profile->{topics} }) {
		my $s = 0;
		for my $term (@{ $t->{terms} }) {
			my ($name, $re, $w) = @$term;
			if    ($title    =~ $re) { $s += $w * TITLE_MULTIPLIER; push @{ $matches{ $t->{name} } }, $name }
			elsif ($abstract =~ $re) { $s += $w;                    push @{ $matches{ $t->{name} } }, $name }
		}
		$score += $s * $t->{weight};
	}
	for my $term (@{ $profile->{exclude} }) {
		my ($name, $re, $w) = @$term;
		if ("$title\n$abstract" =~ $re) { $score -= $w; push @excluded, $name }
	}
	return { score => 0 + sprintf('%.3f', $score), matches => \%matches, excluded => \@excluded };
}

1;
