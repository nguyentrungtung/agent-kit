#!/usr/bin/env bash
# lib-audit.sh — the local audit trail: .agent/local/audit.jsonl (git-ignored), one JSON object per line. Source it; do not execute.
# Sourced by lib.sh (kit scripts, git hooks) and .agent/hooks/_hooklib.sh (agent runtime hooks). It never fails its caller.
#   audit_event <event> [key=value …]   adds ts, event, branch and task (from the branch; a task=… argument wins)
# Events: blocked / asked (a guardrail stopped the agent or asked the human), edited, check_failed, stop_blocked, session_start,
# gate_blocked (a git hook or kit-task gate refused), task (kit-task lifecycle), adr (a human decided).
# Every task worktree writes to the MAIN worktree's log, so one file holds the whole history. Values that look like secrets
# (KEY=…, tokens, Bearer …, user:pass@ in URLs) are redacted and long values cut. Turn it off with `audit_log: false`.
# Read it with .agent/scripts/kit-audit (list, filter, per-task timeline).

audit_file() { # audit_file <project root> → path of the shared log
  local root="$1" common main
  common="$(git -C "$root" rev-parse --git-common-dir 2>/dev/null || true)"
  if [ -n "$common" ]; then
    case "$common" in /*) ;; *) common="$root/$common" ;; esac
    main="$(cd "$common/.." 2>/dev/null && pwd -P || true)"
    if [ -n "$main" ] && [ -d "$main/.agent" ]; then printf '%s/.agent/local/audit.jsonl' "$main"; return 0; fi
  fi
  printf '%s/.agent/local/audit.jsonl' "$root"
}

audit_event() {
  local root="${KIT_ROOT:-${PROJECT_DIR:-}}" ev="${1:-}" f br
  [ -n "$root" ] && [ -n "$ev" ] || return 0
  shift
  case "$(sed -n 's/^audit_log:[[:space:]]*//p' "$root/.agent/project.yaml" 2>/dev/null | head -n1)" in false*|off*|no*|0*) return 0 ;; esac
  f="$(audit_file "$root")"
  mkdir -p "${f%/*}" 2>/dev/null || return 0
  br="$(git -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
  AUDIT_FILE="$f" AUDIT_EV="$ev" AUDIT_BR="$br" perl -MJSON::PP -MPOSIX=strftime -MFcntl=:flock -MEncode=decode_utf8 -e '
    my $dec = sub { my $x = shift // ""; return decode_utf8($x, Encode::FB_DEFAULT); };
    my %e = (ts => strftime("%Y-%m-%dT%H:%M:%S%z", localtime), event => $dec->($ENV{AUDIT_EV}));
    my $br = $dec->($ENV{AUDIT_BR});
    $e{branch} = $br if $br ne "" && $br ne "HEAD";
    $e{task} = $1 if $br =~ /(TASK-[0-9]+)/;
    for my $raw_kv (@ARGV) {
      my $kv = $dec->($raw_kv);
      my ($k, $v) = split /=/, $kv, 2;
      next unless defined $v && $k =~ /^[a-z_]+$/ && $k ne "ts" && $k ne "event";
      $v =~ s/[\r\n\t]+/ /g;
      $v =~ s/\b(Bearer|Basic)\s+[A-Za-z0-9._~+\/=-]{8,}/$1 [REDACTED]/gi;
      # A quoted value may contain spaces, so it ends at its closing quote, not at the first space:
      # matching only up to whitespace leaves PASSWORD="hunter two" in the log untouched.
      my $skey = qr/(?:token|secret|passw(?:or)?d|pwd|api[_-]?key|access[_-]?key|private[_-]?key|authorization|credential)[A-Za-z0-9_-]*/i;
      # key inside a quoted word ("password=my long secret"): the value ends at the closing quote of that word
      $v =~ s/(["\x27])([^"\x27]*?$skey["\x27]?\s*[=:]\s*)(?:(?!\1).)*\1/$1$2\[REDACTED]$1/gi;
      # quoted value (PASSWORD=\x27hunter two\x27): ends at its own closing quote, not at the first space
      $v =~ s/($skey["\x27]?\s*[=:]\s*)(["\x27])(?:(?!\2).)*\2/$1$2\[REDACTED]$2/gi;
      # opening quote that never closes: nothing bounds the value, so drop the rest
      $v =~ s/($skey["\x27]?\s*[=:]\s*)["\x27][^"\x27]*\z/$1\[REDACTED]/gi;
      # bare value: ends at whitespace or a shell separator
      $v =~ s/($skey["\x27]?\s*[=:]\s*(?:(?:Bearer|Basic|Token|ApiKey)\s+)?)[^\s"\x27&;|]+/$1\[REDACTED]/gi;
      # --password <value>: a CLI flag separated by a SPACE has no = or : for the rules above to anchor on
      my $sflag = qr/--(?:password|passwd|pwd|token|secret|credential|api[-_]?key|access[-_]?key|private[-_]?key|client[-_]?secret|auth[-_]?token)/i;
      $v =~ s/($sflag[= ]\s*)(["\x27])(?:(?!\2).)*\2/$1$2\[REDACTED]$2/gi;
      $v =~ s/($sflag[= ]\s*)(?!-)[^\s"\x27&;|]+/$1\[REDACTED]/gi;
      # -u user:pass (curl, git): only the credential form, so `docker run -u 1000` keeps its value
      $v =~ s/((?:^|\s)(?:-u|--user)[= ]\s*)(["\x27])(?:(?!\2).)*:(?:(?!\2).)*\2/$1$2\[REDACTED]$2/gi;
      $v =~ s/((?:^|\s)(?:-u|--user)[= ]\s*)[^\s"\x27&;|]*:[^\s"\x27&;|]+/$1\[REDACTED]/gi;
      # aws configure set aws_secret_access_key <value>: the key is an IDENTIFIER (it must carry a _ or -),
      # so an ordinary English "secret" or "token" in a message is not treated as one
      my $sid = qr/(?=[A-Za-z0-9_-]*[_-])[A-Za-z0-9_-]*(?:secret|token|passw(?:or)?d|pwd|api[_-]?key|access[_-]?key|private[_-]?key|credential)[A-Za-z0-9_-]*/i;
      $v =~ s/\b($sid\s+)(["\x27])(?:(?!\2).)*\2/$1$2\[REDACTED]$2/gi;
      $v =~ s/\b($sid\s+)(?!-)[^\s"\x27&;|]+/$1\[REDACTED]/gi;
      $v =~ s/\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|gl(?:pat|rt|dt|cbt|ptt|oas|soat|ft|imt|agent)-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,}|sk-[A-Za-z0-9_-]{20,})/[REDACTED]/g;
      $v =~ s{(://[^:/\s@]+:)[^@\s]+@}{$1\[REDACTED]@}g;
      $v = substr($v, 0, 400) . "..." if length($v) > 400;
      $e{$k} = $v;
    }
    my $f = $ENV{AUDIT_FILE};
    open(my $lk, ">>", "$f.lock") or exit 0;
    flock($lk, LOCK_EX);
    rename $f, "$f.1" if -f $f && -s $f > 2_000_000;   # one old generation is kept
    open(my $fh, ">>", $f) or exit 0;
    print $fh JSON::PP->new->utf8->canonical->encode(\%e), "\n";
    close $fh;
    close $lk;' -- "$@" 2>/dev/null || true
  return 0
}
