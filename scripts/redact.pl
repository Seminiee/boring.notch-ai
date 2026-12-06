#!/usr/bin/perl
# Line filter used for every local log this fork writes (dev-run.sh app logs, Codex review
# diagnostics). Mirrors UsageTextSanitizer. Errs on the side of removing too much:
# once an absolute path starts, the rest of the line is dropped (paths may contain spaces).
use strict;
use warnings;
$| = 1;    # line-buffered: logs are written as they arrive
while (my $line = <STDIN>) {
    chomp(my $l = $line);
    my $eol = ($line =~ /\n\z/) ? "\n" : "";
    $l =~ s/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/<email>/g;
    # credential headers, plain ("Cookie: …") or JSON-quoted ("\"Cookie\":\"…\""): drop the rest of the line
    $l =~ s/(?:\\*["'])?\b(set-cookie|cookie|proxy-authorization|authorization)\b(?:\\*["'])?\s*[:=].*$/$1: <redacted>/gi;
    $l =~ s/\bBearer\s+\S+/Bearer <redacted>/gi;
    $l =~ s/\b([A-Za-z0-9_\-]*(?:access_?token|refresh_?token|id_?token|client_?secret|api[_\-]?key|token|secret|password|passwd|cookie|session(?:key|_key|_token|id)?|sid))(?:\\*["'])?\s*[:=]\s*(?:\\*"[^"\\]*(?:\\.[^"\\]*)*\\*"|\\*'[^']*\\*'|[^"'\s,;}&]+)/$1=<redacted>/gi;
    $l =~ s/\b(sk-[A-Za-z0-9_\-]{6,}|ghp_[A-Za-z0-9]{16,}|AIza[0-9A-Za-z_\-]{20,})/<redacted>/g;
    $l =~ s{(?<![A-Za-z0-9._\-])~?/(?=[^\s/]).*$}{<path…>};
    $l =~ s{[A-Za-z0-9_\-+/=.]{32,}}{<redacted>}g;
    print $l, $eol;
}
