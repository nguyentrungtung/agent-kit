#!/usr/bin/env bash
# PreToolUse(Bash) guardrail. Blocks: bypassing git hooks, pushing/forcing protected branches,
# destroying work outside kit-task, reading/committing secrets, pipe-to-shell, and asks before deploys.
source "$(dirname "$0")/_hooklib.sh"

# Fail closed if perl regex matching cannot launch or exits unexpectedly (status other than 0/1).
re() {
  local rc=0
  printf '%s' "$2" | P="$1" perl -e 'local $/; my $t = <STDIN> // ""; exit(($t =~ /$ENV{P}/) ? 0 : 1)' || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection regex matcher failed unexpectedly (exit $rc)" "retry or verify perl is available"
}

cmd="$(json_get tool_input.command)" || deny "command inspection failed to read tool_input.command (exit $?)"
[ -z "$cmd" ] && exit 0
cmd_disp="$cmd"
if [ "${#cmd_disp}" -gt 4000 ]; then
  cmd_disp="${cmd_disp:0:4000}...(truncated)"
fi
GB_TMP="$(mktemp -d)" || deny "command inspection failed to allocate temp workspace"
trap 'rm -rf "$GB_TMP"' EXIT
printf '%s' "$cmd" > "$GB_TMP/cmd" || deny "command inspection failed to stage command text"
workdir="$(json_get tool_input.workdir)"
exec_dir="$PROJECT_DIR"
if [ -n "$workdir" ]; then
  case "$workdir" in
    /*) exec_dir="$workdir" ;;
    *)  exec_dir="$PROJECT_DIR/$workdir" ;;
  esac
fi
init_guard_dir=""
if [ "$exec_dir" != "$PROJECT_DIR" ]; then
  init_guard_dir="$(printf '%s' "$exec_dir" | BASE="$PROJECT_DIR" perl -MCwd=realpath -e '
    local $/;
    my $base = realpath($ENV{BASE}) // $ENV{BASE}; $base =~ s{/+$}{};
    my $raw_p = <STDIN> // "";
    my $p = realpath($raw_p) // $raw_p; $p =~ s{/+$}{};
    if ($p eq $base) { print ""; }
    elsif ($p =~ m{^\Q$base\E/(.*)$}) { print $1; }
    elsif ($^O eq "darwin" && $p =~ m{^\Q$base\E/(.*)$}i) { print $1; }
    else { print $p; }
  ')" || deny "command inspection path resolver failed unexpectedly (exit $?)"
fi
c="$(tr '\n' ' ' < "$GB_TMP/cmd")" || deny "command inspection failed to flatten command text (exit $?)"
printf '%s' "$c" > "$GB_TMP/c" || deny "command inspection failed to stage flattened command"
set -f   # no glob expansion when tokenizing the command

# Heredoc bodies the agent writes as DATA — a doc written with cat/tee, a python script that edits a doc — name sudo, .env or
# kit-adr in prose, and that is not a command. Only ONE narrow shape is relaxed; anything else is checked as a whole, as before:
#   [cd <dir> &&] cat > <file> <<'EOF' | tee [-a] <file> <<'EOF' | cat <<'EOF' > <file>   → the body is data (dropped)
#   [cd <dir> &&] python3|node|ruby|perl - <<'EOF'                                       → the body is code (hd_view code)
# with a QUOTED delimiter (bash expands nothing in the body), the heredoc opened on the first line and closed on the last
# (nothing runs after it — writing a script and running it is two commands, and stays strict).
# hd_view cmd → what to check as shell; hd_view code → an interpreter body, checked with its own rules below.
hd_view() {
  MODE="$1" perl -e '
    local $/;
    my $mode = $ENV{MODE};
    my $c = <STDIN> // "";
    my @l = split /\n/, $c, -1; pop @l while @l && $l[-1] =~ /^\s*$/;
    my $strict = sub {
      if ($mode eq "cmd_nl") { print $c }
      elsif ($mode eq "cmd") { print join(" ", split /\n/, $c) }
      exit 0;
    };
    $strict->() unless @l >= 2;
    my $p = qr{[^\s;&|<>`\$()\x27"\\\\]+};                    # a plain path: no quoting, no expansion, no operator
    my $cd = qr{(?:cd\s+$p\s*&&\s*)?};
    my $hd = qr{<<-?\s*([\x27"])([A-Za-z_][A-Za-z0-9_]*)\1};    # quoted delimiter only
    my ($kind, $d);
    if    ($l[0] =~ /^\s*${cd}(?:cat\s*>>?\s*$p|tee\s+(?:-a\s+)?$p)\s*$hd\s*$/) { ($kind, $d) = ("data", $2) }
    elsif ($l[0] =~ /^\s*${cd}cat\s*$hd\s*>>?\s*$p\s*$/)                       { ($kind, $d) = ("data", $2) }
    elsif ($l[0] =~ /^\s*${cd}(?:python[0-9.]*|node|ruby|perl)\s+-\s*$hd\s*$/) { ($kind, $d) = ("code", $2) }
    else  { $strict->() }
    my @body = @l[1 .. $#l - 1];
    $strict->() unless $l[-1] =~ /^\s*\Q$d\E\s*$/ && !grep { /^\s*\Q$d\E\s*$/ } @body;
    print(($mode eq "cmd" || $mode eq "cmd_nl") ? $l[0] : $kind eq "code" ? join(" ", @body) : "");
  ' < "$GB_TMP/cmd"
}
c_cmd="$(hd_view cmd)" || deny "command inspection heredoc parser (cmd) failed unexpectedly (exit $?)"
c_cmd_nl="$(hd_view cmd_nl)" || deny "command inspection heredoc parser (cmd_nl) failed unexpectedly (exit $?)"
c_code="$(hd_view code)" || deny "command inspection heredoc parser (code) failed unexpectedly (exit $?)"
printf '%s' "$c_cmd" > "$GB_TMP/c_cmd" || deny "command inspection failed to stage c_cmd"
printf '%s' "$c_cmd_nl" > "$GB_TMP/c_cmd_nl" || deny "command inspection failed to stage c_cmd_nl"
printf '%s' "$c_code" > "$GB_TMP/c_code" || deny "command inspection failed to stage c_code"

# Commands routed through this repo's kit scripts are trusted (only single commands with no unquoted metacharacters/redirections).
is_trusted_kit_cmd() {
  local rc=0
  PDIR="$PROJECT_DIR" perl -MCwd=realpath -e '
    local $/;
    my $c = <STDIN> // "";
    exit 1 if $c =~ /[\r\n`]/ || $c =~ /\$\(/;
    # Character-level POSIX/Bash quote stripper (handles '\''...'\'', "...", $'\''...'\'', outside-quote \x)
    my ($u, $q) = ("", "");
    my $len = length($c);
    for (my $i = 0; $i < $len; $i++) {
      my $ch = substr($c, $i, 1);
      if ($q eq "") {
        if (substr($c, $i, 2) eq "\$'\''") { $q = "\$'\''"; $u .= " "; $i++; }
        elsif ($ch eq "'\''" || $ch eq "\"") { $q = $ch; $u .= " "; }
        elsif ($ch eq "\\") { $u .= "  "; $i++ if $i + 1 < $len; }
        else { $u .= $ch; }
      } elsif ($q eq "'\''") {
        $q = "" if $ch eq "'\''";
      } else {
        if ($ch eq "\\") { $i++ if $i + 1 < $len; }
        elsif ($ch eq ($q eq "\"" ? "\"" : "'\''")) { $q = ""; }
      }
    }
    exit 1 if $q ne "";
    exit 1 if $u =~ /[;&|<>(){}]/;
    $u =~ s/^\s+//;
    my ($first) = ($u =~ m{^(\S+)});
    # capture the directory now: every later successful match resets $1
    my ($dir) = defined $first ? ($first =~ m{^((?:.*/)?\.agent/scripts)/kit-[a-z-]+$}) : ();
    exit 1 unless defined $dir;
    exit 1 if $first =~ m{/kit-compose$};
    my $norm = $c; $norm =~ s/\\//g; $norm =~ s/\$[\x27\x22]|[\x27\x22]//g;
    exit 1 if $first =~ m{/kit-run$} && $norm =~ /\b(up|down|restart|ops)\b/;
    exit 1 if $first =~ m{/kit-adr$} && $c !~ m{^\s*(?:\./|\S+/)?kit-adr(?:\s+(?:list(?:\s+--json)?|-h|--help|help))?\s*$};
    exit 1 if $first =~ m{/kit-kb$} && $norm =~ /\bpromote\b/;
    if ($dir ne ".agent/scripts") {
      my $pdir = realpath($ENV{PDIR}) // $ENV{PDIR};
      my $target = ($dir =~ m{^/}) ? $dir : "$pdir/$dir";
      my $r = realpath($target);
      my $expected = realpath("$pdir/.agent/scripts");
      exit 1 unless defined($r) && defined($expected) && ($r eq $expected || ($^O eq "darwin" && lc($r) eq lc($expected)));
    }
    exit 0;
  ' < "$GB_TMP/cmd" || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection trusted-kit parser failed unexpectedly (exit $rc)"
}
# a decision is the human's, however the command is spelled (./, bash …, quotes, env vars, a wrapper): ask before the trusted-kit shortcut
has_kit_adr_cmd() {
  local rc=0
  CMD_FILE="$GB_TMP/c_cmd" CODE_FILE="$GB_TMP/c_code" perl -e '
    my $slurp = sub { open my $fh, "<", $_[0] or exit 3; local $/; my $d = <$fh>; close $fh; return $d // ""; };
    my $q = $slurp->($ENV{CMD_FILE});
    my $code = $slurp->($ENV{CODE_FILE});
    # an interpreter body (python3 - <<EOF) runs kit-adr from a string: subprocess.run(["kit-adr", …]), os.system("… kit-adr accept 3")
    exit 0 if $code =~ /[\x27\x22]\s*(?:\S*\/)?kit-adr\b|\bkit-adr\s+(?:accept|reject)\b/;
    $q =~ s/\\//g;
    $q =~ s/\$[\x27\x22]|[\x27\x22]//g;
    exit 0 if $q =~ /\bkit-adr\s+(?:accept|reject)\b/;
    $q =~ s/&?\d*>>?\s*(?:&\d+|&-|\/dev\/null\b)//g;   # fd plumbing (2>&1, >/dev/null) is not a command separator
    for my $seg (split /[;&|\n()]+/, $q) {
      next unless $seg =~ /\bkit-adr\b/;
      if ($seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:(?:env|bash|sh|zsh|dash|timeout\s+\S+|nohup|command|exec)(?:\s+-\S+)*\s+)*(?:\S+\/)?kit-adr\b(?:\s+(?:list(?:\s+--json)?|-h|--help|help))?\s*$/) {
        next;
      }
      # reading / listing the script or its playbook is not a decision (cat, ls, grep … .agent/scripts/kit-adr, …/kit-adr/SKILL.md)
      next if $seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:cat|less|more|head|tail|ls|grep|egrep|rg|wc|file|stat|diff|bat|realpath|readlink|sed\s+-n)\b/;
      if ($seg =~ /(?:^|\s)(?:\S+\/)?kit-adr(?=\s|$)/) { exit 0; }
    }
    exit 1;
  ' || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection kit-adr parser failed unexpectedly (exit $rc)"
}
if has_kit_adr_cmd; then
  ask "recording a decision (kit-adr) — only the human accepts or rejects an ADR; approve only if they asked for it: $cmd_disp"
fi
# the plan approval is the human's: kit-task plan-ok from the agent always asks, however it is spelled (./, bash …, quotes)
has_plan_ok_cmd() {
  local rc=0
  perl -e '
    local $/;
    my $q = <STDIN> // "";
    $q =~ s/\\//g; $q =~ s/\$[\x27\x22]|[\x27\x22]//g;
    for my $seg (split /[;&|\n()\x60]+/, $q) {   # a backtick starts a command too: echo `kit-task plan-ok` runs it
      next if $seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:cat|less|more|head|tail|ls|grep|egrep|rg|wc|file|stat|diff|bat|echo|printf)\b/;
      exit 0 if $seg =~ /(?:^|[\s\/])kit-task\s+plan-ok\b/;   # the subcommand itself — a message that mentions plan-ok is not one
      # …or plan-ok as the first argument of whatever runs ($K plan-ok, kit-tas? plan-ok): the script name need not be spelled out
      exit 0 if $seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:(?:env|bash|sh|zsh|command|exec|nohup)\s+)*\S+\s+plan-ok(?:\s|$)/;
    }
    exit 1;
  ' < "$GB_TMP/c" || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection plan-ok parser failed unexpectedly (exit $rc)"
}
if has_plan_ok_cmd; then
  ask "approving a task plan (kit-task plan-ok) — Allow = YOU approve the plan, after reading §1–§4 of the task file. Deny if you have not said yes to it: $cmd_disp"
fi
# promoting to the personal Obsidian vault requires human approval (kit-kb promote)
has_kit_kb_promote_cmd() {
  local rc=0
  CMD_FILE="$GB_TMP/c_cmd" CODE_FILE="$GB_TMP/c_code" perl -e '
    my $slurp = sub { open my $fh, "<", $_[0] or exit 3; local $/; my $d = <$fh>; close $fh; return $d // ""; };
    my $q = $slurp->($ENV{CMD_FILE});
    my $code = $slurp->($ENV{CODE_FILE});
    exit 0 if $code =~ /[\x27\x22]\s*(?:\S*\/)?kit-kb\b[^\n]*\bpromote\b|\bkit-kb\s+promote\b/;
    $q =~ s/\\//g;
    $q =~ s/\$[\x27\x22]|[\x27\x22]//g;
    $q =~ s/&?\d*>>?\s*(?:&\d+|&-|\/dev\/null\b)//g;
    for my $seg (split /[;&|\n()\x60]+/, $q) {
      next unless $seg =~ /\bkit-kb\b/;
      next if $seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:cat|less|more|head|tail|ls|grep|egrep|rg|wc|file|stat|diff|bat|echo|printf|sed\s+-n)\b/;
      exit 0 if $seg =~ /(?:^|[\s\/])kit-kb\s+promote(?:\s|$)/;
    }
    exit 1;
  ' || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection kit-kb parser failed unexpectedly (exit $rc)"
}
if has_kit_kb_promote_cmd; then
  ask "promoting a note to the personal knowledge vault (kit-kb promote) — write to the vault only with the human'\''s OK: $cmd_disp"
fi
is_trusted_kit_cmd && exit 0

# Unquoted view of $c_cmd (character-level state machine so \" / \'\'' outside quotes never mask shell ops; heredoc data excluded)
unquoted_c="$(perl -e '
  local $/;
  my $s = <STDIN> // "";
  my ($u, $q, $len) = ("", "", length($s));
  for (my $i = 0; $i < $len; $i++) {
    my $ch = substr($s, $i, 1);
    if ($q eq "") {
      if (substr($s, $i, 2) eq "\$'\''") { $q = "\$'\''"; $u .= " "; $i++; }
      elsif ($ch eq "'\''" || $ch eq "\"") { $q = $ch; $u .= " "; }
      elsif ($ch eq "\\") { $u .= "  "; $i++ if $i + 1 < $len; }
      else { $u .= $ch; }
    } elsif ($q eq "'\''") {
      $q = "" if $ch eq "'\''";
    } else {
      if ($ch eq "\\") { $i++ if $i + 1 < $len; }
      elsif ($ch eq ($q eq "\"" ? "\"" : "'\''")) { $q = ""; }
    }
  }
  print $u;
' < "$GB_TMP/c_cmd")" || deny "command inspection quote-stripper failed unexpectedly (exit $?)"

has_guard_redir() {
  local rc=0
  INIT_DIR="$init_guard_dir" perl -e '
    local $/;
    my $guard = qr{(?i)(\.agent/hooks|\.agent/githooks|\.agent/scripts|\.githooks|\.claude/settings[^ \x27"\n]*\.json|\.agents/hooks\.json|\.codex/hooks\.json|\.gemini/settings\.json)};
    my $norm = sub {
      my $w = shift // "";
      $w =~ s{/+}{/}g;
      1 while $w =~ s{/(?:\./)+}{/}g;
      $w =~ s{^\./}{};
      $w =~ s{/\.$}{};
      $w =~ s{/$}{} if length($w) > 1;
      1 while $w =~ s{(?:^|(?<=/))(?!\.\.(?:/|$))([^/]+)/\.\.(?:/|$)}{}g;
      $w =~ s{/$}{} if length($w) > 1;
      return $w;
    };
    my $join_norm = sub {
      my ($base, $add) = @_;
      return $norm->($add) if !defined $base || $base eq "" || $add =~ m{^/};
      return $norm->("$base/$add");
    };
    my $s = <STDIN> // "";
    my ($cur_dir, $prev_dir) = ($ENV{INIT_DIR} // "", undef);
    my (@dir_stack, @pushd_stack, @items);
    my ($seg, $q, $len) = ("", "", length($s));
    for (my $i = 0; $i < $len; $i++) {
      my $ch = substr($s, $i, 1);
      if ($q eq "") {
        if (substr($s, $i, 2) eq "\$\x27") { $q = "\$\x27"; $seg .= "\$\x27"; $i++; }
        elsif ($ch eq "\x27" || $ch eq "\"") { $q = $ch; $seg .= $ch; }
        elsif ($ch eq "\\") { $seg .= substr($s, $i, 2); $i++ if $i + 1 < $len; }
        elsif ($ch eq "(") { push @items, ["CMD", $seg] if $seg =~ /\S/; $seg = ""; push @items, ["LP"]; }
        elsif ($ch eq ")") { push @items, ["CMD", $seg] if $seg =~ /\S/; $seg = ""; push @items, ["RP"]; }
        elsif ($ch =~ /[\r\n;|&]/) {
          if ($ch eq "&" && $i + 1 < $len && substr($s, $i + 1, 1) eq ">") { $seg .= $ch; next; }
          if ($ch eq "&" && $i > 0 && substr($s, $i - 1, 1) eq ">") { $seg .= $ch; next; }
          push @items, ["CMD", $seg] if $seg =~ /\S/; $seg = "";
        }
        elsif ($ch eq "#" && ($seg eq "" || $seg =~ /\s$/)) { $i++ while $i + 1 < $len && substr($s, $i + 1, 1) ne "\n"; }
        else { $seg .= $ch; }
      } elsif ($q eq "\x27") {
        $seg .= $ch; $q = "" if $ch eq "\x27";
      } else {
        $seg .= $ch;
        if ($ch eq "\\") { $seg .= substr($s, ++$i, 1) if $i + 1 < $len; }
        elsif ($ch eq ($q eq "\"" ? "\"" : "\x27")) { $q = ""; }
      }
    }
    push @items, ["CMD", $seg] if $seg =~ /\S/;
    for my $item (@items) {
      my $kind = $item->[0];
      if ($kind eq "LP") { push @dir_stack, [$cur_dir, $prev_dir, [@pushd_stack]]; next; }
      if ($kind eq "RP") {
        if (@dir_stack) { my $st = pop @dir_stack; ($cur_dir, $prev_dir, @pushd_stack) = ($st->[0], $st->[1], @{$st->[2]}); }
        next;
      }
      my $g = $item->[1];
      # 1) Check output redirect targets resolved against $cur_dir
      my ($rq, $rlen, $cur, $has, $expect) = ("", length($g), "", 0, 0);
      my $flush = sub {
        if ($has) {
          if ($expect) {
            exit 0 if $norm->($cur) =~ $guard || $join_norm->($cur_dir, $cur) =~ $guard;
            $expect = 0;
          }
          $cur = ""; $has = 0;
        }
      };
      for (my $i = 0; $i < $rlen; $i++) {
        my $ch = substr($g, $i, 1);
        if ($rq eq "") {
          if (substr($g, $i, 2) eq "\$\x27") { $rq = "\$\x27"; $has = 1; $i++; }
          elsif ($ch eq "\x27" || $ch eq "\"") { $rq = $ch; $has = 1; }
          elsif ($ch eq "\\") { $cur .= substr($g, ++$i, 1) if $i + 1 < $rlen; $has = 1; }
          elsif ($ch =~ /\s/) { $flush->(); }
          elsif ($ch eq ">") {
            $flush->();
            $i++ while $i + 1 < $rlen && substr($g, $i + 1, 1) =~ /[>|&]/;
            $expect = 1;
          } else { $cur .= $ch; $has = 1; }
        } elsif ($rq eq "\x27") {
          if ($ch eq "\x27") { $rq = ""; } else { $cur .= $ch; }
        } else {
          if ($ch eq "\\") { $cur .= substr($g, ++$i, 1) if $i + 1 < $rlen; }
          elsif ($ch eq ($rq eq "\"" ? "\"" : "\x27")) { $rq = ""; }
          else { $cur .= $ch; }
        }
      }
      $flush->();
      # 2) Track cd / pushd / popd transitions
      my @toks; my ($t, $in, $tq) = ("", 0, "");
      for (my $i = 0; $i < $rlen; $i++) {
        my $ch = substr($g, $i, 1);
        if ($tq eq "") {
          if ($ch =~ /\s/) { push @toks, $t if $in; $t = ""; $in = 0; }
          elsif (substr($g, $i, 2) eq "\$\x27") { $tq = "\$\x27"; $in = 1; $i++; }
          elsif ($ch eq "\x27" || $ch eq "\"") { $tq = $ch; $in = 1; }
          elsif ($ch eq "\\") { $t .= substr($g, ++$i, 1) if $i + 1 < $rlen; $in = 1; }
          else { $t .= $ch; $in = 1; }
        } elsif ($tq eq "\x27") {
          if ($ch eq "\x27") { $tq = ""; } else { $t .= $ch; }
        } else {
          if ($ch eq "\\") { $t .= substr($g, ++$i, 1) if $i + 1 < $rlen; }
          elsif ($ch eq ($tq eq "\"" ? "\"" : "\x27")) { $tq = ""; }
          else { $t .= $ch; }
        }
      }
      push @toks, $t if $in;
      shift @toks while @toks && $toks[0] =~ /^(?:!|\{|\}|then|do|else|elif|[A-Za-z_][A-Za-z0-9_]*=.*)$/;
      next unless @toks;
      if ($toks[0] eq "cd" || $toks[0] eq "pushd") {
        my $is_pushd = ($toks[0] eq "pushd");
        shift @toks;
        while (@toks && $toks[0] =~ /^-[A-Za-z]+$/) { shift @toks; }
        shift @toks if @toks && $toks[0] eq "--";
        if ($is_pushd) {
          if (!@toks) {
            if (@pushd_stack) { my $top = pop @pushd_stack; push @pushd_stack, $cur_dir; $prev_dir = $cur_dir; $cur_dir = $top; }
          } elsif ($toks[0] eq "-") {
            push @pushd_stack, $cur_dir;
            if (defined $prev_dir) { ($cur_dir, $prev_dir) = ($prev_dir, $cur_dir); } else { $prev_dir = $cur_dir; $cur_dir = ""; }
          } elsif ($toks[0] ne "" && $toks[0] !~ /^[~\$]/) {
            push @pushd_stack, $cur_dir; $prev_dir = $cur_dir; $cur_dir = $join_norm->($cur_dir, $toks[0]);
          }
        } else {
          if (!@toks || $toks[0] eq "" || $toks[0] =~ /^[~\$]/) { $prev_dir = $cur_dir; $cur_dir = ""; }
          elsif ($toks[0] eq "-") {
            if (defined $prev_dir) { ($cur_dir, $prev_dir) = ($prev_dir, $cur_dir); } else { $prev_dir = $cur_dir; $cur_dir = ""; }
          } else { $prev_dir = $cur_dir; $cur_dir = $join_norm->($cur_dir, $toks[0]); }
        }
      } elsif ($toks[0] eq "popd") {
        $prev_dir = $cur_dir;
        $cur_dir = @pushd_stack ? pop(@pushd_stack) : "";
      }
    }
    exit 1;
  ' < "$GB_TMP/c_cmd_nl" || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection redirect parser failed unexpectedly (exit $rc)"
}

# 1) Never bypass hooks / guardrails
re '--no-verify\b' "$c_cmd" && deny "--no-verify bypasses quality/secret hooks" "fix the reported problem, then commit normally"
re 'core\.hooksPath' "$c_cmd" && deny "changing core.hooksPath disables git hooks"
re '\b(HUSKY|KIT_SKIP[A-Z_]*|KIT_ALLOW[A-Z_]*|KIT_RELEASE_PREP|SKIP)=' "$c_cmd" && deny "skipping hooks via env vars is not allowed"
has_guard_mut() {
  local rc=0
  CMD_FILE="$GB_TMP/c_cmd_nl" CODE_FILE="$GB_TMP/c_code" INIT_DIR="$init_guard_dir" perl -e '
    my $slurp = sub { open my $fh, "<", $_[0] or exit 3; local $/; my $d = <$fh>; close $fh; return $d // ""; };
    my $cmd_txt = $slurp->($ENV{CMD_FILE});
    my $code_txt = $slurp->($ENV{CODE_FILE});
    my $guard = qr{(?i)(\.agent/hooks|\.agent/githooks|\.agent/scripts|\.githooks|\.claude/settings[^ \x27"\n]*\.json|\.agents/hooks\.json|\.codex/hooks\.json|\.gemini/settings\.json)};
    my $mut = qr{(?:^|[\s;&|()])(?:\S*/)?(?:rm|mv|cp|chmod|chown|truncate|ln|tee|install|sponge|dd|shred|unlink)\b|(?:^|[\s;&|()])(?:\S*/)?g?(?:sed|perl)\s+(?:-\S+\s+)*(?:-[A-Za-z]*i|--in-place\b)|(?:^|[\s;&|()])(?:\S*/)?[gm]?awk\s+(?:-\S+\s+)*-i\s*inplace\b};
    my $code_write = qr/\b(open|write|unlink|remove|rename|chmod|rmtree|replace|write_text|write_bytes|copy|move|Path)\b/i;
    if ($code_txt =~ $guard && $code_txt =~ $code_write) {
      exit 0;
    }
    my $norm = sub {
      my $w = shift // "";
      $w =~ s{/+}{/}g;
      1 while $w =~ s{/(?:\./)+}{/}g;
      $w =~ s{^\./}{};
      $w =~ s{/\.$}{};
      $w =~ s{/$}{} if length($w) > 1;
      1 while $w =~ s{(?:^|(?<=/))(?!\.\.(?:/|$))([^/]+)/\.\.(?:/|$)}{}g;
      $w =~ s{/$}{} if length($w) > 1;
      return $w;
    };
    my $join_norm = sub {
      my ($base, $add) = @_;
      return $norm->($add) if !defined $base || $base eq "" || $add =~ m{^/};
      return $norm->("$base/$add");
    };
    my $final_dir = $ENV{INIT_DIR} // "";
    sub scan_mut {
      my ($s, $depth, $init_dir) = @_;
      return 0 if $depth > 5;
      my ($cur_dir, $prev_dir) = ($init_dir // "", undef);
      my (@dir_stack, @pushd_stack, @items);
      my ($seg, $q, $n) = ("", "", length($s));
      for (my $i = 0; $i < $n; $i++) {
        my $ch = substr($s, $i, 1);
        if ($q eq "" || $q eq "\"") {
          if (substr($s, $i, 2) eq "\$(") {
            my ($j, $pd, $iq, $sub) = ($i + 2, 1, "", "");
            while ($j < $n && $pd > 0) {
              my $c2 = substr($s, $j, 1);
              if ($iq eq "") {
                if (substr($s, $j, 2) eq "\$\x27") { $iq = "\$\x27"; $sub .= "\$\x27"; $j += 2; next; }
                elsif ($c2 eq "\x27" || $c2 eq "\"") { $iq = $c2; $sub .= $c2; }
                elsif ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
                elsif ($c2 eq "(") { $pd++; $sub .= $c2; }
                elsif ($c2 eq ")") { $pd--; last if $pd == 0; $sub .= $c2; }
                else { $sub .= $c2; }
              } elsif ($iq eq "\x27") {
                $iq = "" if $c2 eq "\x27"; $sub .= $c2;
              } else {
                if ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
                elsif ($c2 eq ($iq eq "\"" ? "\"" : "\x27")) { $iq = ""; }
                $sub .= $c2;
              }
              $j++;
            }
            push @items, ["SUB", $sub] if $sub =~ /\S/;
            $seg .= " __SUB__ ";
            $i = $j; next;
          }
          if ($ch eq "`") {
            my ($j, $sub) = ($i + 1, "");
            while ($j < $n) {
              my $c2 = substr($s, $j, 1);
              if ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
              last if $c2 eq "`";
              $sub .= $c2; $j++;
            }
            push @items, ["SUB", $sub] if $sub =~ /\S/;
            $seg .= " __SUB__ ";
            $i = $j; next;
          }
        }
        if ($q eq "") {
          if (substr($s, $i, 2) eq "\$\x27") { $q = "\$\x27"; $seg .= "\$\x27"; $i++; }
          elsif ($ch eq "\x27" || $ch eq "\"") { $q = $ch; $seg .= $ch; }
          elsif ($ch eq "\\") { $seg .= substr($s, $i, 2); $i++ if $i + 1 < $n; }
          elsif ($ch eq "(") { push @items, ["CMD", $seg] if $seg =~ /\S/; $seg = ""; push @items, ["LP"]; }
          elsif ($ch eq ")") { push @items, ["CMD", $seg] if $seg =~ /\S/; $seg = ""; push @items, ["RP"]; }
          elsif ($ch =~ /[\r\n;|&]/) { push @items, ["CMD", $seg] if $seg =~ /\S/; $seg = ""; }
          elsif ($ch eq "#" && ($seg eq "" || $seg =~ /\s$/)) { $i++ while $i + 1 < $n && substr($s, $i + 1, 1) ne "\n"; }
          else { $seg .= $ch; }
        } elsif ($q eq "\x27") {
          $seg .= $ch; $q = "" if $ch eq "\x27";
        } else {
          $seg .= $ch;
          if ($ch eq "\\") { $seg .= substr($s, ++$i, 1) if $i + 1 < $n; }
          elsif ($ch eq ($q eq "\"" ? "\"" : "\x27")) { $q = ""; }
        }
      }
      push @items, ["CMD", $seg] if $seg =~ /\S/;

      ITEM: for my $item (@items) {
        my $kind = $item->[0];
        if ($kind eq "LP") { push @dir_stack, [$cur_dir, $prev_dir, [@pushd_stack]]; next ITEM; }
        if ($kind eq "RP") {
          if (@dir_stack) { my $st = pop @dir_stack; ($cur_dir, $prev_dir, @pushd_stack) = ($st->[0], $st->[1], @{$st->[2]}); }
          next ITEM;
        }
        if ($kind eq "SUB") { return 1 if scan_mut($item->[1], $depth + 1, $cur_dir); next ITEM; }
        my $g = $item->[1];
        my @toks; my ($t, $in, $tq) = ("", 0, "");
        my $glen = length($g);
        for (my $i = 0; $i < $glen; $i++) {
          my $ch = substr($g, $i, 1);
          if ($tq eq "") {
            if ($ch =~ /\s/) { push @toks, $t if $in; $t = ""; $in = 0; }
            elsif (substr($g, $i, 2) eq "\$\x27") { $tq = "\$\x27"; $in = 1; $i++; }
            elsif ($ch eq "\x27" || $ch eq "\"") { $tq = $ch; $in = 1; }
            elsif ($ch eq "\\") { $t .= substr($g, ++$i, 1) if $i + 1 < $glen; $in = 1; }
            else { $t .= $ch; $in = 1; }
          } elsif ($tq eq "\x27") {
            if ($ch eq "\x27") { $tq = ""; } else { $t .= $ch; }
          } else {
            if ($ch eq "\\") { $t .= substr($g, ++$i, 1) if $i + 1 < $glen; }
            elsif ($ch eq ($tq eq "\"" ? "\"" : "\x27")) { $tq = ""; }
            else { $t .= $ch; }
          }
        }
        push @toks, $t if $in;
        my $wrap_dir = "";
        while (@toks) {
          if ($toks[0] =~ /^(?:!|\{|\}|then|do|else|elif|nohup|sudo)$/) { shift @toks; next; }
          if ($toks[0] eq "time") { shift @toks; shift @toks if @toks && $toks[0] eq "-p"; next; }
          if ($toks[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @toks; next; }
          if ($toks[0] eq "cd" || $toks[0] eq "pushd") {
            my $is_pushd = ($toks[0] eq "pushd");
            shift @toks;
            while (@toks && $toks[0] =~ /^-[A-Za-z]+$/) { shift @toks; }
            shift @toks if @toks && $toks[0] eq "--";
            if ($is_pushd) {
              if (!@toks) {
                if (@pushd_stack) { my $top = pop @pushd_stack; push @pushd_stack, $cur_dir; $prev_dir = $cur_dir; $cur_dir = $top; }
              } elsif ($toks[0] eq "-") {
                push @pushd_stack, $cur_dir;
                if (defined $prev_dir) { ($cur_dir, $prev_dir) = ($prev_dir, $cur_dir); } else { $prev_dir = $cur_dir; $cur_dir = ""; }
              } elsif ($toks[0] ne "" && $toks[0] !~ /^[~\$]/) {
                push @pushd_stack, $cur_dir; $prev_dir = $cur_dir; $cur_dir = $join_norm->($cur_dir, $toks[0]);
              }
            } else {
              if (!@toks || $toks[0] eq "" || $toks[0] =~ /^[~\$]/) { $prev_dir = $cur_dir; $cur_dir = ""; }
              elsif ($toks[0] eq "-") {
                if (defined $prev_dir) { ($cur_dir, $prev_dir) = ($prev_dir, $cur_dir); } else { $prev_dir = $cur_dir; $cur_dir = ""; }
              } else { $prev_dir = $cur_dir; $cur_dir = $join_norm->($cur_dir, $toks[0]); }
            }
            next ITEM;
          }
          if ($toks[0] eq "popd") {
            $prev_dir = $cur_dir;
            $cur_dir = @pushd_stack ? pop(@pushd_stack) : "";
            next ITEM;
          }
          if ($toks[0] =~ m{^(?:.*/)?env$}) {
            shift @toks;
            while (@toks) {
              if ($toks[0] eq "--") { shift @toks; last; }
              if (($toks[0] eq "-C" || $toks[0] eq "--chdir") && @toks > 1) { shift @toks; $wrap_dir = $join_norm->($wrap_dir, shift @toks); next; }
              if ($toks[0] =~ /^--chdir=(.+)$/) { $wrap_dir = $join_norm->($wrap_dir, $1); shift @toks; next; }
              if ($toks[0] =~ /^(?:-[uPa]|--unset|--argv0)$/ && @toks > 1) { splice @toks, 0, 2; next; }
              if ($toks[0] =~ /^-/) { shift @toks; next; }
              if ($toks[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @toks; next; }
              last;
            }
            next;
          }
          if ($toks[0] eq "command") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) { my $f = shift @toks; next ITEM if $f =~ /[vV]/; last if $f eq "--"; }
            next;
          }
          if ($toks[0] eq "exec") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) { my $f = shift @toks; shift @toks if $f eq "-a" && @toks; last if $f eq "--"; }
            next;
          }
          if ($toks[0] eq "nice") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) { my $f = shift @toks; shift @toks if $f eq "-n" && @toks; last if $f eq "--"; }
            next;
          }
          if ($toks[0] eq "timeout") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) { my $f = shift @toks; shift @toks if ($f eq "-s" || $f eq "-k") && @toks; last if $f eq "--"; }
            shift @toks if @toks;
            next;
          }
          if ($toks[0] eq "eval") {
            shift @toks;
            return 1 if @toks && scan_mut(join(" ", @toks), $depth + 1, $cur_dir);
            next ITEM;
          }
          if ($toks[0] =~ m{^(?:.*/)?(?:ba|z|da|k|a)?sh$}) {
            shift @toks;
            while (@toks) {
              my $f = shift @toks;
              if ($f =~ /^-[A-Za-z]*c$/ && @toks) { return 1 if scan_mut($toks[0], $depth + 1, $cur_dir); next ITEM; }
              last unless $f =~ /^-/;
            }
            next ITEM;
          }
          last;
        }
        next ITEM unless @toks;
        my $eff_dir = $join_norm->($cur_dir, $wrap_dir);
        # allow running .agent/scripts/kit-* when it is merely argv[0], not a target of a mutator
        my $argv0 = $join_norm->($eff_dir, $toks[0]);
        next ITEM if $argv0 =~ m{(?:^|/)\.agent/scripts/kit-[a-z-]+$};
        (my $cmd = $toks[0]) =~ s{.*/}{};
        my @rest = @toks[1 .. $#toks];
        my $is_inpl_sed = ($cmd =~ /^g?(?:sed|perl)$/) && grep { /^-[A-Za-z]*i/ || /^--in-place/ } @rest;
        my $is_inpl_awk = 0;
        if ($cmd =~ /^[gm]?awk$/) {
          for (my $ai = 0; $ai < @rest; $ai++) {
            if ($rest[$ai] eq "-i" && $ai + 1 < @rest && $rest[$ai + 1] eq "inplace") { $is_inpl_awk = 1; last; }
            if ($rest[$ai] =~ /^-iinplace$/) { $is_inpl_awk = 1; last; }
          }
        }
        my $is_mut = ($cmd =~ /^(?:rm|mv|cp|chmod|chown|truncate|ln|tee|install|sponge|dd|shred|unlink)$/)
                     || $is_inpl_sed || $is_inpl_awk || ($g =~ $mut);
        next ITEM unless $is_mut;
        return 1 if $g =~ $guard;
        # Collect candidate path arguments for this mutator and resolve against $eff_dir
        my @targets;
        if ($cmd eq "dd") {
          for my $a (@rest) { push @targets, $1 if $a =~ /^of=(.+)$/; }
        } elsif ($is_inpl_sed || $is_inpl_awk) {
          my ($has_ef, $skip_script, $end_opts) = (0, 0, 0);
          for (my $ai = 0; $ai < @rest; $ai++) {
            my $a = $rest[$ai];
            if (!$end_opts && $a eq "--") { $end_opts = 1; next; }
            if (!$end_opts && $a =~ /^-/) {
              if ($cmd =~ /^g?sed$/ && $a eq "-i" && $ai + 1 < @rest && $rest[$ai + 1] eq "") { $ai++; next; }
              if ($a =~ /^-[ef]$/ && $ai + 1 < @rest) { $has_ef = 1; $ai++; next; }
              if ($a =~ /^-(?:e|f).+/) { $has_ef = 1; next; }
              if ($is_inpl_awk && $a eq "-i" && $ai + 1 < @rest && $rest[$ai + 1] eq "inplace") { $ai++; next; }
              if ($a =~ /^-[vF]$/ && $ai + 1 < @rest) { $ai++; next; }
              next;
            }
            if (!$has_ef && !$skip_script) { $skip_script = 1; next; }
            push @targets, $a;
          }
        } elsif ($cmd eq "chmod" || $cmd eq "chown") {
          my ($got_mode, $end_opts) = (0, 0);
          for my $a (@rest) {
            if (!$end_opts && $a eq "--") { $end_opts = 1; next; }
            if (!$end_opts && $a =~ /^-/) { $got_mode = 1 if $a =~ /^--reference=/; next; }
            if (!$got_mode) { $got_mode = 1; next; }
            push @targets, $a;
          }
        } elsif ($cmd eq "truncate") {
          my $end_opts = 0;
          for (my $ai = 0; $ai < @rest; $ai++) {
            my $a = $rest[$ai];
            if (!$end_opts && $a eq "--") { $end_opts = 1; next; }
            if (!$end_opts && $a =~ /^-/) { $ai++ if $a =~ /^-(?:s|r|-size|-reference)$/ && $ai + 1 < @rest; next; }
            push @targets, $a;
          }
        } else {
          my $end_opts = 0;
          for (my $ai = 0; $ai < @rest; $ai++) {
            my $a = $rest[$ai];
            if (!$end_opts && $a eq "--") { $end_opts = 1; next; }
            if (!$end_opts && $a =~ /^-/) {
              if (($a eq "-t" || $a eq "--target-directory") && $ai + 1 < @rest) { push @targets, $rest[++$ai]; next; }
              if ($a =~ /^--target-directory=(.+)$/) { push @targets, $1; next; }
              if ($cmd eq "install" && $a =~ /^-[mogST]$/ && $ai + 1 < @rest) { $ai++; next; }
              next;
            }
            push @targets, $a;
          }
        }
        for my $p (@targets) {
          next if !defined $p || $p eq "";
          return 1 if $norm->($p) =~ $guard || $join_norm->($eff_dir, $p) =~ $guard;
        }
      }
      $final_dir = $cur_dir if $depth == 0;
      return 0;
    }
    exit 0 if scan_mut($cmd_txt, 0, $ENV{INIT_DIR} // "");
    if ($code_txt ne "" && $final_dir ne "" && $code_txt =~ $code_write) {
      while ($code_txt =~ /(?:\x27([^\x27\n]+)\x27|"([^"\n]+)")/g) {
        my $lit = $1 // $2;
        exit 0 if $join_norm->($final_dir, $lit) =~ $guard;
      }
    }
    exit 1;
  ' || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection mutation parser failed unexpectedly (exit $rc)"
}
if has_guard_redir || has_guard_mut; then
  deny "guardrail files can only be changed by a human"
fi

# 2) Protected branches: no push, no force, no history rewrite (wrapper/subshell/cd/global-flag aware git parser; heredoc data excluded, newlines preserved)
git_info="$(perl -e '
  local $/;
  my $cmd_txt = <STDIN> // "";
  my %needs_arg = map { $_ => 1 } qw(-c -C --git-dir --work-tree --namespace --super-prefix --config-env --exec-path);
  sub join_dir {
    my ($base, $add) = @_;
    return $base if !defined $add || $add eq "";
    return $add if $add =~ m{^/};
    return "__UNRESOLVED__" if defined $base && $base eq "__UNRESOLVED__";
    return $add if !defined $base || $base eq "";
    return "$base/$add";
  }
  sub scan_shell {
    my ($s, $depth, $init_dir, $init_prev) = @_;
    return if $depth > 5;
    my $cur_dir = $init_dir // "";
    my $prev_dir = $init_prev;
    my (@dir_stack, @pushd_stack);
    my (@cmds, $cur, $q) = ();
    $cur = ""; $q = "";
    my $len = length($s);
    for (my $i = 0; $i < $len; $i++) {
      my $ch = substr($s, $i, 1);
      if ($q eq "" || $q eq "\"") {
        if (substr($s, $i, 2) eq "\$(") {
          my ($j, $pd, $iq, $sub) = ($i + 2, 1, "", "");
          while ($j < $len && $pd > 0) {
            my $c2 = substr($s, $j, 1);
            if ($iq eq "") {
              if (substr($s, $j, 2) eq "\$'\''") { $iq = "\$'\''"; $sub .= "\$'\''"; $j += 2; next; }
              elsif ($c2 eq "'\''" || $c2 eq "\"") { $iq = $c2; $sub .= $c2; }
              elsif ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
              elsif ($c2 eq "(") { $pd++; $sub .= $c2; }
              elsif ($c2 eq ")") { $pd--; last if $pd == 0; $sub .= $c2; }
              else { $sub .= $c2; }
            } elsif ($iq eq "'\''") {
              $iq = "" if $c2 eq "'\''";
              $sub .= $c2;
            } else {
              if ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
              elsif ($c2 eq ($iq eq "\"" ? "\"" : "'\''")) { $iq = ""; }
              $sub .= $c2;
            }
            $j++;
          }
          push @cmds, ["SUB", $sub] if $sub =~ /\S/;
          $cur .= " __SUB__ ";
          $i = $j;
          next;
        }
        if ($ch eq "`") {
          my ($j, $sub) = ($i + 1, "");
          while ($j < $len) {
            my $c2 = substr($s, $j, 1);
            if ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
            last if $c2 eq "`";
            $sub .= $c2; $j++;
          }
          push @cmds, ["SUB", $sub] if $sub =~ /\S/;
          $cur .= " __SUB__ ";
          $i = $j;
          next;
        }
      }
      if ($q eq "") {
        if (substr($s, $i, 2) eq "\$'\''") { $q = "\$'\''"; $cur .= "\$'\''"; $i++; }
        elsif ($ch eq "'\''" || $ch eq "\"") { $q = $ch; $cur .= $ch; }
        elsif ($ch eq "\\") { $cur .= substr($s, $i, 2); $i++ if $i + 1 < $len; }
        elsif ($ch eq "(") { push @cmds, ["CMD", $cur] if $cur =~ /\S/; $cur = ""; push @cmds, ["LP"]; }
        elsif ($ch eq ")") { push @cmds, ["CMD", $cur] if $cur =~ /\S/; $cur = ""; push @cmds, ["RP"]; }
        elsif ($ch =~ /[\r\n;|&]/) { push @cmds, ["CMD", $cur] if $cur =~ /\S/; $cur = ""; }
        elsif ($ch eq "#" && ($cur eq "" || $cur =~ /\s$/)) { $i++ while $i + 1 < $len && substr($s, $i + 1, 1) ne "\n"; }
        else { $cur .= $ch; }
      } elsif ($q eq "'\''") {
        $cur .= $ch; $q = "" if $ch eq "'\''";
      } else {
        $cur .= $ch;
        if ($ch eq "\\") { if ($i + 1 < $len) { $cur .= substr($s, ++$i, 1); } }
        elsif ($ch eq ($q eq "\"" ? "\"" : "'\''")) { $q = ""; }
      }
    }
    push @cmds, ["CMD", $cur] if $cur =~ /\S/;

    LINE: for my $item (@cmds) {
      my $kind = $item->[0];
      if ($kind eq "LP") { push @dir_stack, [$cur_dir, $prev_dir, [@pushd_stack]]; next LINE; }
      if ($kind eq "RP") {
        if (@dir_stack) { my $st = pop @dir_stack; ($cur_dir, $prev_dir, @pushd_stack) = ($st->[0], $st->[1], @{$st->[2]}); }
        next LINE;
      }
      if ($kind eq "SUB") { scan_shell($item->[1], $depth + 1, $cur_dir, $prev_dir); next LINE; }
      my $line = $item->[1];
      my (@toks, $t, $in, $tq) = ();
      $t = ""; $in = 0; $tq = "";
      my $llen = length($line);
      for (my $i = 0; $i < $llen; $i++) {
        my $ch = substr($line, $i, 1);
        if ($tq eq "") {
          if ($ch =~ /\s/) { push @toks, $t if $in; $t = ""; $in = 0; }
          elsif (substr($line, $i, 2) eq "\$'\''") { $tq = "\$'\''"; $in = 1; $i++; }
          elsif ($ch eq "'\''" || $ch eq "\"") { $tq = $ch; $in = 1; }
          elsif ($ch eq "\\") { $t .= substr($line, ++$i, 1) if $i + 1 < $llen; $in = 1; }
          else { $t .= $ch; $in = 1; }
        } elsif ($tq eq "'\''") {
          if ($ch eq "'\''") { $tq = ""; } else { $t .= $ch; }
        } else {
          if ($ch eq "\\") { $t .= substr($line, ++$i, 1) if $i + 1 < $llen; }
          elsif ($ch eq ($tq eq "\"" ? "\"" : "'\''")) { $tq = ""; }
          else { $t .= $ch; }
        }
      }
      push @toks, $t if $in;
      my ($wrap_dir, $env_git_dir) = ("", "");
      while (@toks) {
        if ($toks[0] =~ /^(?:!|\{|\}|then|do|else|elif|nohup)$/) { shift @toks; next; }
        if ($toks[0] eq "time") { shift @toks; shift @toks if @toks && $toks[0] eq "-p"; next; }
        if ($toks[0] =~ /^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/) {
          $env_git_dir = $2 if $1 eq "GIT_DIR";
          shift @toks; next;
        }
        if ($toks[0] eq "cd" || $toks[0] eq "pushd") {
          my $is_pushd = ($toks[0] eq "pushd");
          shift @toks;
          while (@toks && $toks[0] =~ /^-[A-Za-z]+$/) { shift @toks; }
          shift @toks if @toks && $toks[0] eq "--";
          if ($is_pushd) {
            if (!@toks) {
              if (@pushd_stack) {
                my $top = pop @pushd_stack;
                push @pushd_stack, $cur_dir;
                $prev_dir = $cur_dir;
                $cur_dir = $top;
              } else {
                $prev_dir = $cur_dir;
                $cur_dir = "__UNRESOLVED__";
              }
            } elsif ($toks[0] eq "-") {
              push @pushd_stack, $cur_dir;
              if (defined $prev_dir) { ($cur_dir, $prev_dir) = ($prev_dir, $cur_dir); }
              else { $prev_dir = $cur_dir; $cur_dir = "__UNRESOLVED__"; }
            } elsif ($toks[0] eq "" || $toks[0] =~ /^[~]/ || index($toks[0], "\$") >= 0 || $toks[0] =~ /__SUB__/) {
              push @pushd_stack, $cur_dir;
              $prev_dir = $cur_dir;
              $cur_dir = "__UNRESOLVED__";
            } else {
              push @pushd_stack, $cur_dir;
              $prev_dir = $cur_dir;
              $cur_dir = join_dir($cur_dir, $toks[0]);
            }
          } else {
            if (!@toks || $toks[0] eq "") {
              $prev_dir = $cur_dir;
              $cur_dir = "__UNRESOLVED__";
            } elsif ($toks[0] eq "-") {
              if (defined $prev_dir) { ($cur_dir, $prev_dir) = ($prev_dir, $cur_dir); }
              else { $prev_dir = $cur_dir; $cur_dir = "__UNRESOLVED__"; }
            } elsif ($toks[0] =~ /^[~]/ || index($toks[0], "\$") >= 0 || $toks[0] =~ /__SUB__/) {
              $prev_dir = $cur_dir;
              $cur_dir = "__UNRESOLVED__";
            } else {
              $prev_dir = $cur_dir;
              $cur_dir = join_dir($cur_dir, $toks[0]);
            }
          }
          next LINE;
        }
        if ($toks[0] eq "popd") {
          $prev_dir = $cur_dir;
          $cur_dir = @pushd_stack ? pop(@pushd_stack) : "__UNRESOLVED__";
          next LINE;
        }
        if ($toks[0] =~ m{^(?:.*/)?env$}) {
          shift @toks;
          while (@toks) {
            if ($toks[0] eq "--") { shift @toks; last; }
            if (($toks[0] eq "-C" || $toks[0] eq "--chdir") && @toks > 1) {
              shift @toks; my $d = shift @toks;
              $wrap_dir = join_dir($wrap_dir, $d);
              next;
            }
            if ($toks[0] =~ /^--chdir=(.+)$/) {
              my $d = $1; shift @toks;
              $wrap_dir = join_dir($wrap_dir, $d);
              next;
            }
            if ($toks[0] =~ /^(?:-[uPa]|--unset|--argv0)$/ && @toks > 1) { splice @toks, 0, 2; next; }
            if ($toks[0] =~ /^-/) { shift @toks; next; }
            if ($toks[0] =~ /^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/) {
              $env_git_dir = $2 if $1 eq "GIT_DIR";
              shift @toks; next;
            }
            last;
          }
          next;
        }
        if ($toks[0] eq "command") {
          shift @toks;
          while (@toks && $toks[0] =~ /^-/) {
            my $f = shift @toks;
            next LINE if $f =~ /[vV]/;
            last if $f eq "--";
          }
          next;
        }
        if ($toks[0] eq "exec") {
          shift @toks;
          while (@toks && $toks[0] =~ /^-/) {
            my $f = shift @toks;
            shift @toks if $f eq "-a" && @toks;
            last if $f eq "--";
          }
          next;
        }
        if ($toks[0] eq "nice") {
          shift @toks;
          while (@toks && $toks[0] =~ /^-/) {
            my $f = shift @toks;
            shift @toks if $f eq "-n" && @toks;
            last if $f eq "--";
          }
          next;
        }
        if ($toks[0] eq "timeout") {
          shift @toks;
          while (@toks && $toks[0] =~ /^-/) {
            my $f = shift @toks;
            shift @toks if ($f eq "-s" || $f eq "-k") && @toks;
            last if $f eq "--";
          }
          shift @toks if @toks; # duration
          next;
        }
        if ($toks[0] eq "eval") {
          shift @toks;
          scan_shell(join(" ", @toks), $depth + 1, $cur_dir, $prev_dir) if @toks;
          next LINE;
        }
        if ($toks[0] =~ m{^(?:.*/)?(?:ba|z|da|k|a)?sh$}) {
          shift @toks;
          while (@toks) {
            my $f = shift @toks;
            if ($f =~ /^-[A-Za-z]*c$/ && @toks) { scan_shell($toks[0], $depth + 1, $cur_dir, $prev_dir); next LINE; }
            last unless $f =~ /^-/;
          }
          next LINE;
        }
        last;
      }
      next unless @toks && ($toks[0] eq "git" || $toks[0] =~ m{/git$});
      shift @toks;
      my $gdir = join_dir($cur_dir, $wrap_dir);
      my $git_dir = $env_git_dir;
      while (@toks && $toks[0] =~ /^-/) {
        my $fl = shift @toks;
        last if $fl eq "--";
        my $add_c = "";
        if ($fl eq "-C" && @toks) { $add_c = shift @toks; }
        elsif ($fl =~ /^-C(.+)$/) { $add_c = $1; }
        elsif ($fl eq "--git-dir" && @toks) { $git_dir = shift @toks; }
        elsif ($fl =~ /^--git-dir=(.+)$/) { $git_dir = $1; }
        elsif ($needs_arg{$fl} && @toks) { shift @toks; }
        if ($add_c ne "") {
          $gdir = join_dir($gdir, $add_c);
        }
      }
      next unless @toks;
      my $sub = shift @toks;
      print "$sub\x1f$gdir\x1f$git_dir\x1f" . join(" ", @toks) . "\n";
    }
  }
  scan_shell($cmd_txt, 0, "");
' < "$GB_TMP/c_cmd_nl")" || deny "command inspection git parser failed unexpectedly (exit $?)"

while IFS=$'\x1f' read -r gsub gdir gitdir gargs; do
  [ -n "${gsub:-}" ] || continue
  if [ "$gdir" = "__UNRESOLVED__" ] && [ -z "${gitdir:-}" ]; then
    case "$gsub" in
      push)
        re '(^|\s)(-f|--force)(\s|$)|(^|\s)\+\S+' "$gargs" && deny "force push is not allowed" "use: .agent/scripts/kit-task rollback (keeps a backup branch)"
        re '(^|\s)--delete(\s|$)|(^|\s):\S+' "$gargs" && deny "deleting remote refs needs a human"
        for tok in $gargs; do
          case "$tok" in -*) continue ;; esac
          t="${tok#*:}"; t="${t#refs/heads/}"
          if [[ "$t" =~ $PROTECTED_RE ]]; then deny "pushing to protected branch '$t'" "open a PR: .agent/scripts/kit-task finish"; fi
        done
        if re '^(\s*-\S+)*(\s+[A-Za-z0-9_.-]+)?\s*$' "$gargs"; then
          deny "cannot verify target branch after unresolved directory change (e.g. cd - / cd \$VAR)" "pass an explicit path with cd <dir> or git -C <dir>"
        fi ;;
      commit|merge|rebase|cherry-pick|revert)
        deny "cannot verify target branch after unresolved directory change (e.g. cd - / cd \$VAR)" "pass an explicit path with cd <dir> or git -C <dir>" ;;
      reset|clean|checkout|restore|stash|tag|branch|update-ref|reflog|filter-branch|filter-repo)
        re '^(reset\s+.*--hard|clean\s+.*-\S*f|checkout\s+--\s+\.|restore\s+(--\S+\s+)*\.(\s|$)|stash\s+(drop|clear)|tag\s+-d\s+kit/|branch\s+-D|update-ref\s+-d|reflog\s+expire|filter-branch|filter-repo)' "$gsub $gargs" \
          && deny "this git command destroys work without a backup" "use: .agent/scripts/kit-task rollback [--to base|cp-N]  or  kit-task abandon" ;;
    esac
    continue
  fi
  target_dir="$exec_dir"
  if [ -n "$gdir" ] && [ "$gdir" != "__UNRESOLVED__" ]; then
    case "$gdir" in /*) target_dir="$gdir" ;; *) target_dir="$exec_dir/$gdir" ;; esac
  fi
  git_cmd=(git -C "$target_dir")
  [ -n "${gitdir:-}" ] && git_cmd+=(--git-dir="$gitdir")
  case "$gsub" in
    push)
      re '(^|\s)(-f|--force)(\s|$)|(^|\s)\+\S+' "$gargs" && deny "force push is not allowed" "use: .agent/scripts/kit-task rollback (keeps a backup branch)"
      re '(^|\s)--delete(\s|$)|(^|\s):\S+' "$gargs" && deny "deleting remote refs needs a human"
      branch="$("${git_cmd[@]}" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
      has_refspec=0
      for tok in $gargs; do
        case "$tok" in -*) continue ;; esac
        # second+ non-flag arg is a refspec; single non-flag arg might be remote name
        if [ $has_refspec -eq 0 ]; then has_refspec=1; fi
        t="${tok#*:}"; t="${t#refs/heads/}"
        if [[ "$t" =~ $PROTECTED_RE ]]; then deny "pushing to protected branch '$t'" "open a PR: .agent/scripts/kit-task finish"; fi
      done
      if [[ "$branch" =~ $PROTECTED_RE ]] && re '^(\s*-\S+)*(\s+[A-Za-z0-9_.-]+)?\s*$' "$gargs"; then
        deny "current branch '$branch' is protected" "start a task: .agent/scripts/kit-task start TASK-NNN"
      fi ;;
    commit|merge|rebase|cherry-pick|revert)
      branch="$("${git_cmd[@]}" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
      [[ "$branch" =~ $PROTECTED_RE ]] && deny "do not commit/merge directly on protected branch '$branch'" "start a task branch: .agent/scripts/kit-task start TASK-NNN" ;;
    reset|clean|checkout|restore|stash|tag|branch|update-ref|reflog|filter-branch|filter-repo)
      re '^(reset\s+.*--hard|clean\s+.*-\S*f|checkout\s+--\s+\.|restore\s+(--\S+\s+)*\.(\s|$)|stash\s+(drop|clear)|tag\s+-d\s+kit/|branch\s+-D|update-ref\s+-d|reflog\s+expire|filter-branch|filter-repo)' "$gsub $gargs" \
        && deny "this git command destroys work without a backup" "use: .agent/scripts/kit-task rollback [--to base|cp-N]  or  kit-task abandon" ;;
  esac
done <<< "$git_info"

# 3) Secrets: never read, print, copy or stage env/key files
envfile='(^|[\s/"'"'"'=])\.env(\.(?!([A-Za-z0-9_-]+\.)?(example|sample|template|dist)(?=$|[\s"'"'"';|&)]))[A-Za-z0-9_.-]+)?(?=$|[\s"'"'"';|&)])'
keyfile='\.(pem|key|p12|pfx|jks|keystore)\b|\bid_(rsa|ed25519|ecdsa|dsa)\b|\.aws/credentials|\.ssh/|\.kube/config|\.npmrc|\.pypirc|\.netrc|\.docker/config\.json'
# Filter out non-file prose in quoted commit/tag messages (-m "...") and pure echo/printf literals (without redirects/pipes to shells),
# while keeping actual file arguments (cat ".env", cp ".env" x, python open(".env")) and env-var prints ($SECRET) strictly blocked.
c_sec="$(perl -e '
  local $/;
  my $cmd_txt = <STDIN> // "";
  # Parse double-quoted string starting at $pos (pointing to opening "); returns ($end_idx, \@substs)
  sub scan_dq {
    my ($s, $pos) = @_;
    my @subs;
    my ($n, $i) = (length($s), $pos + 1);
    while ($i < $n) {
      my $ch = substr($s, $i, 1);
      if ($ch eq "\\") { $i += 2; next; }
      if ($ch eq "\"") { return ($i, \@subs); }
      if (substr($s, $i, 2) eq "\$(") {
        my ($j, $pd, $iq, $sub) = ($i + 2, 1, "", "");
        while ($j < $n && $pd > 0) {
          my $c2 = substr($s, $j, 1);
          if ($iq eq "") {
            if (substr($s, $j, 2) eq "\$\x27") { $iq = "\$\x27"; $sub .= "\$\x27"; $j += 2; next; }
            elsif ($c2 eq "\x27" || $c2 eq "\"") { $iq = $c2; $sub .= $c2; }
            elsif ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
            elsif ($c2 eq "(") { $pd++; $sub .= $c2; }
            elsif ($c2 eq ")") { $pd--; last if $pd == 0; $sub .= $c2; }
            else { $sub .= $c2; }
          } elsif ($iq eq "\x27") {
            $iq = "" if $c2 eq "\x27"; $sub .= $c2;
          } else {
            if ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
            elsif ($c2 eq ($iq eq "\"" ? "\"" : "\x27")) { $iq = ""; }
            $sub .= $c2;
          }
          $j++;
        }
        push @subs, $sub if $sub =~ /\S/;
        $i = $j + 1; next;
      }
      if ($ch eq "`") {
        my ($j, $sub) = ($i + 1, "");
        while ($j < $n) {
          my $c2 = substr($s, $j, 1);
          if ($c2 eq "\\" && $j + 1 < $n) {
            my $nx = substr($s, $j + 1, 1);
            $sub .= ($nx =~ /[\$`\\"]/) ? $nx : "\\$nx";
            $j += 2; next;
          }
          last if $c2 eq "`";
          $sub .= $c2; $j++;
        }
        push @subs, $sub if $sub =~ /\S/;
        $i = $j + 1; next;
      }
      $i++;
    }
    return ($n - 1, \@subs);
  }
  # Strip only non-executable prose in git commit/tag -m/--message values; retain command substitutions
  sub strip_git_msg {
    my ($t) = @_;
    my ($out, $i, $n) = ("", 0, length($t));
    while ($i < $n) {
      if (substr($t, $i) =~ /^((?:^|\s)(?:-[A-Za-z]*m|--message)(?:=|\s+))/) {
        my $flag = $1;
        my $j = $i + length($flag);
        if ($j < $n && substr($t, $j, 1) eq "\x27") {
          my $k = index($t, "\x27", $j + 1);
          if ($k >= 0) { $out .= " "; $i = $k + 1; next; }
        } elsif ($j < $n && substr($t, $j, 1) eq "\"") {
          my ($end, $subs) = scan_dq($t, $j);
          $out .= @$subs ? (" ; " . join(" ; ", @$subs) . " ") : " ";
          $i = $end + 1; next;
        }
      }
      $out .= substr($t, $i, 1);
      $i++;
    }
    return $out;
  }
  my @segs; # each entry: { text => ..., sep => ..., in_sub => 0|1, piped_out => 0|1 }
  sub parse_segs {
    my ($s, $in_sub, $depth) = @_;
    return if $depth > 5;
    my ($seg, $q, $n) = ("", "", length($s));
    my @paren_starts;
    my $push_seg = sub {
      my ($sep) = @_;
      push @segs, { text => $seg, sep => $sep, in_sub => $in_sub, piped_out => 0 } if $seg =~ /\S/;
      $seg = "";
    };
    for (my $i = 0; $i < $n; $i++) {
      my $ch = substr($s, $i, 1);
      if ($q eq "") {
        if (substr($s, $i, 2) eq "\$(") {
          my ($j, $pd, $iq, $sub) = ($i + 2, 1, "", "");
          while ($j < $n && $pd > 0) {
            my $c2 = substr($s, $j, 1);
            if ($iq eq "") {
              if (substr($s, $j, 2) eq "\$\x27") { $iq = "\$\x27"; $sub .= "\$\x27"; $j += 2; next; }
              elsif ($c2 eq "\x27" || $c2 eq "\"") { $iq = $c2; $sub .= $c2; }
              elsif ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
              elsif ($c2 eq "(") { $pd++; $sub .= $c2; }
              elsif ($c2 eq ")") { $pd--; last if $pd == 0; $sub .= $c2; }
              else { $sub .= $c2; }
            } elsif ($iq eq "\x27") {
              $iq = "" if $c2 eq "\x27"; $sub .= $c2;
            } else {
              if ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
              elsif ($c2 eq ($iq eq "\"" ? "\"" : "\x27")) { $iq = ""; }
              $sub .= $c2;
            }
            $j++;
          }
          $seg .= substr($s, $i, $j - $i + 1);
          parse_segs($sub, 1, $depth + 1) if $sub =~ /\S/;
          $i = $j; next;
        }
        if ($ch eq "`") {
          my ($j, $sub) = ($i + 1, "");
          while ($j < $n) {
            my $c2 = substr($s, $j, 1);
            if ($c2 eq "\\") { $sub .= substr($s, $j, 2); $j += 2; next; }
            last if $c2 eq "`";
            $sub .= $c2; $j++;
          }
          $seg .= substr($s, $i, $j - $i + 1);
          parse_segs($sub, 1, $depth + 1) if $sub =~ /\S/;
          $i = $j; next;
        }
        if ($ch eq "\\") { $seg .= substr($s, $i, 2); $i++ if $i + 1 < $n; next }
        if (substr($s, $i, 2) eq "\$\x27") { $q = "\$\x27"; $seg .= "\$\x27"; $i++; next }
        if ($ch eq "\x27") { $q = $ch; $seg .= $ch; next }
        if ($ch eq "\"") {
          my ($end, $subs) = scan_dq($s, $i);
          $seg .= substr($s, $i, $end - $i + 1);
          $i = $end; next;
        }
        if ($ch eq "#" && ($seg eq "" || $seg =~ /\s$/)) { $i++ while $i + 1 < $n && substr($s, $i + 1, 1) ne "\n"; next }
        if ($ch eq "(") { $push_seg->("("); push @paren_starts, scalar(@segs); next }
        if ($ch eq ")") {
          $push_seg->(")");
          if (@paren_starts) {
            my $start = pop @paren_starts;
            my $rest = substr($s, $i + 1);
            if ($rest =~ /^\s*(?:\|(?!\|)|\|&|>)/) {
              $segs[$_]{piped_out} = 1 for ($start .. $#segs);
            }
          }
          next;
        }
        if (substr($s, $i, 2) eq "||") { $push_seg->("||"); $i++; next }
        if (substr($s, $i, 2) eq "|&") { $push_seg->("|&"); $i++; next }
        if (substr($s, $i, 2) eq "&&") { $push_seg->("&&"); $i++; next }
        if ($ch eq "|") { $push_seg->("|"); next }
        if ($ch =~ /[;&\n]/) { $push_seg->($ch); next }
        $seg .= $ch; next;
      }
      $seg .= $ch;
      if ($q eq "\$\x27" && $ch eq "\\") { $seg .= substr($s, ++$i, 1) if $i + 1 < $n; next }
      $q = "" if $ch eq "\x27";
    }
    $push_seg->("");
  }
  parse_segs($cmd_txt, 0, 0);
  my %git_opt_arg = map { $_ => 1 } qw(-c -C --git-dir --work-tree --namespace --super-prefix --config-env --exec-path);
  sub is_git_commit_or_tag {
    my ($t) = @_;
    return 0 unless $t =~ /^\s*(?:\S+\/)?git(?:\s|$)/;
    my @w = ($t =~ /(?:"(?:[^"\\]|\\.)*"|\x27[^\x27]*\x27|\S+)/g);
    shift @w;
    while (@w && $w[0] =~ /^-/) {
      my $fl = shift @w;
      last if $fl eq "--";
      shift @w if $git_opt_arg{$fl} && @w;
    }
    return (@w && ($w[0] eq "commit" || $w[0] eq "tag")) ? 1 : 0;
  }
  my @out;
  for my $g (@segs) {
    my $t = $g->{text};
    if (is_git_commit_or_tag($t)) {
      $t = strip_git_msg($t);
    } elsif ($t =~ /^\s*(?:echo|printf)\b/
             && !$g->{in_sub} && !$g->{piped_out}
             && $g->{sep} ne "|" && $g->{sep} ne "|&"
             && $t !~ /[<>`]/ && $t !~ /\$\(/) {
      $t =~ s/\x27[^\x27]*\x27/ /g;
      $t =~ s/"(?:[^"\\]|\\.)*"/ /g;
    }
    push @out, $t;
  }
  print join(" ; ", @out);
' < "$GB_TMP/c_cmd_nl")" || deny "command inspection secret-context parser failed unexpectedly (exit $?)"
# an interpreter body (python3 - <<'EOF') gets the same file rules as a command: open(".env"), os.system("cat .env | head")
if re "$envfile" "$c_sec" || re "$keyfile" "$c_sec" || re "$envfile" "$c_code" || re "$keyfile" "$c_code"; then
  re '\bgit\s+(rm\s+--cached|check-ignore)\b' "$c_cmd" || \
  deny "commands touching secret files (.env, keys, credentials) are blocked" "reference variable NAMES from .env.example; ask the human to set values"
fi
re '^\s*(printenv|env|set|export\s+-p|declare\s+-x)\s*($|[|;&>])' "$c_cmd" && deny "dumping environment variables can leak secrets"
re '(?i)echo\s+.*\$\{?[A-Z_]*(SECRET|TOKEN|PASSWORD|PASSWD|API_?KEY|PRIVATE)' "$c_cmd" && deny "printing secret env vars is not allowed"
re '\bgit\s+add\s+(-\S*f\b|--force)' "$c_cmd" && deny "git add --force can stage ignored secret files"

# 4) Dangerous shell (evaluated on $c_cmd — heredoc data stripped; sudo checked in command position, not quoted echo/commit prose)
re '\b(curl|wget)\b[^|]*\|\s*(sudo\s+)?(ba|z|da)?sh\b' "$c_cmd" && deny "piping downloads into a shell is not allowed"
re '\brm\s+(-\S*\s+)*-\S*[rR]\S*\s+(-\S+\s+)*("|'"'"')?(/|~|\$HOME|\.|\.\.|\*|\.git|\.agent)("|'"'"')?(\s|/?$|/\*)' "$c_cmd" \
  && deny "recursive delete of a critical path" "delete specific files/dirs by name"
# sudo as a command: command position in $c_cmd_nl (also inside $(...) / `...` / bash -c) or in $c_code — not inside quoted echo/commit prose
has_sudo_cmd() {
  local rc=0
  perl -e '
    local $/;
    my $cmd_txt = <STDIN> // "";
    sub check_s {
      my ($s, $d) = @_; return 0 if $d > 4;
      my ($seg, $q, $n) = ("", "", length($s));
      my @segs;
      for (my $i = 0; $i < $n; $i++) {
        my $ch = substr($s, $i, 1);
        if ($q eq "" || $q eq "\"") {
          if (substr($s, $i, 2) eq "\$(") {
            my ($j, $pd, $sub) = ($i + 2, 1, "");
            while ($j < $n && $pd > 0) {
              my $c2 = substr($s, $j, 1);
              $pd++ if $c2 eq "("; $pd-- if $c2 eq ")";
              last if $pd == 0; $sub .= $c2; $j++;
            }
            return 1 if check_s($sub, $d + 1);
            $i = $j; next;
          }
          if ($ch eq "`") {
            my ($j, $sub) = ($i + 1, "");
            while ($j < $n && substr($s, $j, 1) ne "`") { $sub .= substr($s, $j++, 1); }
            return 1 if check_s($sub, $d + 1);
            $i = $j; next;
          }
        }
        if ($q eq "") {
          if ($ch eq "\\") { $seg .= substr($s, $i, 2); $i++ if $i + 1 < $n; next }
          if ($ch eq "\x27" || $ch eq "\"") { $q = $ch; $seg .= $ch; next }
          if ($ch eq "#" && ($seg eq "" || $seg =~ /\s$/)) { $i++ while $i + 1 < $n && substr($s, $i + 1, 1) ne "\n"; next }
          if ($ch =~ /[;&|\n()]/) { push @segs, $seg; $seg = ""; next }
          $seg .= $ch; next;
        }
        $seg .= $ch;
        if ($q eq "\"" && $ch eq "\\") { $seg .= substr($s, ++$i, 1) if $i + 1 < $n; next }
        $q = "" if $ch eq $q;
      }
      push @segs, $seg;
      for my $g (@segs) {
        $g =~ s/^\s+//;
        next if $g eq "";
        my @toks; my ($t, $in, $tq) = ("", 0, "");
        my $glen = length($g);
        for (my $i = 0; $i < $glen; $i++) {
          my $ch = substr($g, $i, 1);
          if ($tq eq "") {
            if ($ch =~ /\s/) { push @toks, $t if $in; $t = ""; $in = 0; }
            elsif (substr($g, $i, 2) eq "\$\x27") { $tq = "\$\x27"; $in = 1; $i++; }
            elsif ($ch eq "\x27" || $ch eq "\"") { $tq = $ch; $in = 1; }
            elsif ($ch eq "\\") { $t .= substr($g, ++$i, 1) if $i + 1 < $glen; $in = 1; }
            else { $t .= $ch; $in = 1; }
          } elsif ($tq eq "\x27") {
            if ($ch eq "\x27") { $tq = ""; } else { $t .= $ch; }
          } else {
            if ($ch eq "\\") { $t .= substr($g, ++$i, 1) if $i + 1 < $glen; }
            elsif ($ch eq ($tq eq "\"" ? "\"" : "\x27")) { $tq = ""; }
            else { $t .= $ch; }
          }
        }
        push @toks, $t if $in;
        # Strip leading wrappers / env assignments with explicit option arity
        my $skip_seg = 0;
        while (@toks) {
          if ($toks[0] =~ /^(?:!|\{|\}|then|do|else|elif|nohup)$/) { shift @toks; next; }
          if ($toks[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @toks; next; }
          if ($toks[0] eq "time") { shift @toks; shift @toks if @toks && ($toks[0] eq "-p" || $toks[0] eq "--"); next; }
          if ($toks[0] eq "command") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) {
              my $f = shift @toks;
              if ($f =~ /[vV]/) { $skip_seg = 1; last; }
              last if $f eq "--";
            }
            last if $skip_seg;
            next;
          }
          if ($toks[0] eq "exec") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) {
              my $f = shift @toks;
              shift @toks if $f eq "-a" && @toks;
              last if $f eq "--";
            }
            next;
          }
          if ($toks[0] eq "nice") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) {
              my $f = shift @toks;
              shift @toks if ($f eq "-n" || $f eq "--adjustment") && @toks;
              last if $f eq "--";
            }
            next;
          }
          if ($toks[0] =~ m{^(?:.*/)?env$}) {
            shift @toks;
            while (@toks) {
              my $f = $toks[0];
              if ($f eq "--") { shift @toks; last; }
              if ($f eq "-") { shift @toks; next; }
              if ($f =~ /^(?:-[iv0]*[uCPa]|--unset|--chdir|--argv0|--default-signal|--ignore-signal|--block-signal)$/ && @toks > 1) {
                splice @toks, 0, 2; next;
              }
              if ($f =~ /^(?:-[iv0]*S|--split-string)$/ && @toks > 1) {
                shift @toks; my $ss = shift @toks;
                return 1 if check_s($ss, $d + 1);
                next;
              }
              if ($f =~ /^--split-string=(.*)$/) {
                my $ss = $1; shift @toks;
                return 1 if check_s($ss, $d + 1);
                next;
              }
              if ($f =~ /^-/) { shift @toks; next; }
              if ($f =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @toks; next; }
              last;
            }
            next;
          }
          if ($toks[0] eq "timeout") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) {
              my $f = shift @toks;
              shift @toks if ($f eq "-s" || $f eq "-k" || $f eq "--signal" || $f eq "--kill-after") && @toks;
              last if $f eq "--";
            }
            shift @toks if @toks; # duration
            next;
          }
          if ($toks[0] eq "xargs") {
            shift @toks;
            while (@toks && $toks[0] =~ /^-/) {
              my $f = shift @toks;
              shift @toks if $f =~ /^(?:-[ILnPdEsJRa]|--max-args|--max-procs|--replace|--delimiter|--arg-file)$/ && @toks;
              last if $f eq "--";
            }
            next;
          }
          last;
        }
        next if $skip_seg || !@toks;
        return 1 if $toks[0] =~ m{^(?:.*/)?sudo$};
        if ($toks[0] =~ m{^(?:.*/)?(?:ba|z|da|k|a)?sh$}) {
          shift @toks;
          while (@toks) {
            my $f = shift @toks;
            if ($f =~ /^-[A-Za-z]*c$/ && @toks) { return 1 if check_s($toks[0], $d + 1); last; }
            last unless $f =~ /^-/;
          }
        } elsif ($toks[0] eq "eval") {
          shift @toks;
          return 1 if @toks && check_s(join(" ", @toks), $d + 1);
        }
      }
      return 0;
    }
    exit(check_s($cmd_txt, 0) ? 0 : 1);
  ' < "$GB_TMP/c_cmd_nl" || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection sudo parser failed unexpectedly (exit $rc)"
}
{ has_sudo_cmd || re '(?:^|[\s\x27"\x60;&|(\[,])sudo(?:[\x27"\x60]|\s+[-A-Za-z0-9_./$])' "$c_code"; } && deny "sudo is not allowed for the agent"
re '\bchmod\s+(-R\s+)?777\b' "$c_cmd" && deny "chmod 777 is insecure"

# 5) Deploy / publish / infra changes → a human must approve
# Strip quoted prose inside pure echo/printf/git commit -m so docs/commit subjects mentioning prod/DROP TABLE/deploy do not false-ask;
# also inspect executable interpreter heredoc bodies ($c_code) while excluding non-executable data heredocs.
c_exec="$c_sec"
c_code_argv=""
if [ -n "$c_code" ]; then
  c_code_argv="$(perl -e 'local $/; my $s = <STDIN> // ""; $s =~ s/[\x27"]\s*,\s*[\x27"]/ /g; print $s' < "$GB_TMP/c_code")" \
    || deny "command inspection code-argv normalizer failed unexpectedly (exit $?)"
fi
deploy='\b(terraform\s+(apply|destroy|import|state\s+rm)|kubectl\s+(apply|delete|scale|rollout|patch|edit|create|replace|drain)|helm\s+(install|upgrade|uninstall|rollback)|docker\s+push|npm\s+publish|yarn\s+publish|pnpm\s+publish|mvn\s+\S*\s*deploy|gradlew?\s+\S*publish|cargo\s+publish|twine\s+upload|gh\s+release\s+create|glab\s+release\s+create|vercel\s+.*--prod|netlify\s+deploy\s+.*--prod|firebase\s+deploy|fly(ctl)?\s+deploy|serverless\s+deploy|aws\s+\S+\s+(delete|terminate|put-secret|update-secret|rm)|gcloud\s+.*\s(delete|deploy)|az\s+.*\s(delete|deploy)|psql\s+.*(prod|production)|DROP\s+(TABLE|DATABASE)|TRUNCATE\s+TABLE)'
# 6) Data: production targets/warehouses need a human
data_prod='(--target[= ]+(prod|production)\b|\b(dbt|sqlmesh)\b.*\bprod(uction)?\b|airflow\s+(dags\s+(trigger|backfill|delete)|tasks\s+clear))'
if re "$data_prod" "$c_exec" || { [ -n "$c_code" ] && { re "$data_prod" "$c_code" || re "$data_prod" "$c_code_argv"; }; }; then
  ask "data command against production / scheduler state: $cmd_disp"
fi

# 7) Local docker is fine via kit-run/kit-compose (dev); staging/prod mutations or destroying data/images need a human
norm_c="$(printf '%s\n%s' "$c_exec" "$c_code_argv" | tr -d "\"'\\\\")"   # tr gets "'\\ — a lone trailing \ makes GNU tr warn on stderr
def_cenv="$(cfg_hook compose_default_env)"; def_cenv="${def_cenv:-dev}"
if re '\b(kit-compose|docker(-compose|\s+compose))\b.*\b(up|down|restart|stop|rm|exec|pull|create|start|kill|build|run)\b' "$norm_c"; then
  # -p / --project-name / COMPOSE_PROJECT_NAME select the stack exactly as --env does, and the rename warning in
  # kit-compose and kit-doctor hands out `docker compose -p <project>-prod down` as the remediation to run
  if re '((--env|--profile)([= ]|\s+)+(staging|prod|production)\b|KIT_ENV=(staging|prod|production)\b|(-f|--file|--env-file|-p|--project-name)([= ]|\s+)*[^ ]*(staging|prod|production)[^ ]*|COMPOSE_PROJECT_NAME=[^ ]*(staging|prod|production)[^ ]*)' "$norm_c"; then
    ask "docker compose mutation targeting staging/production: $cmd_disp"
  elif ! re '((--env|--profile)([= ]|\s+)+dev\b|KIT_ENV=dev\b)' "$norm_c" && re '^(staging|prod|production)$' "$def_cenv"; then
    ask "docker compose mutation with compose_default_env='$def_cenv': $cmd_disp"
  fi
elif re '\bkit-run\b.*\b(up|down|restart)\b' "$norm_c"; then
  if re 'KIT_ENV=(staging|prod|production)\b' "$norm_c" || re '^(staging|prod|production)$' "$def_cenv"; then
    ask "kit-run docker mutation targeting staging/production: $cmd_disp"
  fi
fi
re '\b(kit-compose|docker(-compose|\s+compose)?)\b.*\bdown\b.*\s(-v|--volumes)\b|\bdocker\s+(volume\s+(rm|prune)|system\s+prune|image\s+prune|rmi)\b' "$norm_c" \
  && ask "destroys local Docker data/images: $cmd_disp"
extra="$(cfg_hook ask_commands_extra)"
if re "(?i)$deploy" "$c_exec" || { [ -n "$c_code" ] && { re "(?i)$deploy" "$c_code" || re "(?i)$deploy" "$c_code_argv"; }; }; then
  ask "deploy/publish/infra/destructive-data command: $cmd_disp"
fi
if [ -n "$extra" ] && { re "$extra" "$c_exec" || { [ -n "$c_code" ] && { re "$extra" "$c_code" || re "$extra" "$c_code_argv"; }; }; }; then
  ask "project rule (ask_commands_extra): $cmd_disp"
fi

# 8) Decisions belong to the human — the same rule guard-files applies to Edit/Write, for writes from the shell
writes='(>|\btee\b|\bsed\b[^|;&\n]*\s(-[0-9a-zA-Z]*i|--in-place\b)|\bperl\b[^|;&\n]*\s(-[0-9a-zA-Z]*i|--in-place\b)|\b[gm]?awk\b[^|;&\n]*\s-i\s*inplace\b|\bsponge\b|\bdd\b[^|;&\n]*\bof=|\bpython3?\b|\bnode\b|\bruby\b|\bed\b|\bex\s)'
# fd plumbing (2>/dev/null, 2>&1, &>/dev/null) writes no file
c_w="$(perl -e 'local $/; $_ = <STDIN> // ""; s/&?\d*>>?\s*(?:&\d+|&-|\/dev\/null\b)//g; print' < "$GB_TMP/c")" \
  || deny "command inspection redirect-stripper failed unexpectedly (exit $?)"
printf '%s' "$c_w" > "$GB_TMP/c_w" || deny "command inspection failed to stage c_w"
# The audit log is the record of what the agent did: rewriting, truncating or deleting it needs the human; reading is
# free. Only the pipeline segment that names the log decides, so `tail audit.jsonl | python3 -m json.tool` stays a read
# while `python3 -c "...audit.jsonl...write_text()"` — which needs no shell redirection at all — is asked about.
has_audit_write() {
  local rc=0
  W="$writes" perl -e '
    local $/;
    my ($w, $s) = ($ENV{W}, <STDIN> // "");
    my ($SQ, $DQ, $BS) = (chr(39), chr(34), chr(92));
    # split on UNQUOTED separators only, keeping quoted text: the ; in
    # python3 -c "from pathlib import Path; Path(...).write_text()" does not start a new command
    my ($seg, $q, @segs, $n) = ("", "");
    $n = length $s;
    for (my $i = 0; $i < $n; $i++) {
      my $ch = substr($s, $i, 1);
      if ($q eq "") {
        if ($ch eq $BS) { $seg .= substr($s, ++$i, 1) if $i < $n; next }
        if ($ch eq $SQ || $ch eq $DQ) { $q = $ch; next }
        if ($ch =~ /[|;&\n]/) { push @segs, $seg; $seg = ""; next }
        $seg .= $ch; next;
      }
      if ($ch eq $q) { $q = ""; next }
      if ($q eq $DQ && $ch eq $BS) { $seg .= substr($s, ++$i, 1) if $i < $n; next }
      $seg .= $ch;
    }
    push @segs, $seg;
    for my $g (@segs) {
      next unless $g =~ /audit\.jsonl/;
      exit 0 if $g =~ /$w/ || $g =~ /\b(rm|mv|cp|truncate|shred|unlink)\b/;
    }
    exit 1;
  ' < "$GB_TMP/c_w" || rc=$?
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]; then
    return "$rc"
  fi
  deny "command inspection audit-log parser failed unexpectedly (exit $rc)"
}
if has_audit_write; then
  ask "changing or deleting the audit log (.agent/local/audit.jsonl) — read it with .agent/scripts/kit-audit: $cmd_disp"
fi
# What a command writes to: redirect targets, tee, sed/perl -i, cp/mv/install/rsync destinations, yq -i, git checkout/restore
# paths (SUBST marks a rewrite: sed/perl -i, a copy or checkout over the file); SCRIPT for an interpreter (its target cannot be read). Heredoc bodies are data, not commands. Rough by design: it only
# decides whether to ASK, and errs towards the path the command names.
write_targets="$(perl -e '
  local $/;
  my $raw_cmd = <STDIN> // "";
  my (@out, $hd);
  my $norm = sub {
    my $w = shift // "";
    $w =~ s{/+}{/}g;
    1 while $w =~ s{/(?:\./)+}{/}g;
    $w =~ s{^\./}{};
    $w =~ s{/\.$}{};
    $w =~ s{/$}{} if length($w) > 1;
    1 while $w =~ s{(?:^|(?<=/))(?!\.\.(?:/|$))([^/]+)/\.\.(?:/|$)}{}g;
    $w =~ s{/$}{} if length($w) > 1;
    return $w;
  };
  my $extract_redirs = sub {
    my $s = shift;
    my ($q, $len) = ("", length($s));
    my ($cur, $has, $expect) = ("", 0, 0);
    my @res;
    my $flush = sub {
      if ($has) {
        if ($expect) {
          my $t = $norm->($cur);
          push @res, $t if $t ne "" && $t !~ /^&(?:\d+|-)$/;
          $expect = 0;
        }
        $cur = ""; $has = 0;
      }
    };
    for (my $i = 0; $i < $len; $i++) {
      my $ch = substr($s, $i, 1);
      if ($q eq "") {
        if (substr($s, $i, 2) eq "\$\x27") { $q = "\$\x27"; $has = 1; $i++; }
        elsif ($ch eq "\x27" || $ch eq "\"") { $q = $ch; $has = 1; }
        elsif ($ch eq "\\") { $cur .= substr($s, ++$i, 1) if $i + 1 < $len; $has = 1; }
        elsif ($ch =~ /\s|[;|&()]/) { $flush->(); $expect = 0 if $ch =~ /[;|&()]/; }
        elsif ($ch eq ">") {
          $flush->();
          $i++ if $i + 1 < $len && substr($s, $i + 1, 1) =~ /[>|]/;
          $expect = 1;
        } else { $cur .= $ch; $has = 1; }
      } elsif ($q eq "\x27") {
        if ($ch eq "\x27") { $q = ""; } else { $cur .= $ch; }
      } else {
        if ($ch eq "\\") { $cur .= substr($s, ++$i, 1) if $i + 1 < $len; }
        elsif ($ch eq ($q eq "\"" ? "\"" : "\x27")) { $q = ""; }
        else { $cur .= $ch; }
      }
    }
    $flush->();
    return @res;
  };
  for my $l (split /\n/, $raw_cmd) {
    if (defined $hd) { $hd = undef if $l =~ /^\s*\Q$hd\E\s*$/; next }
    $hd = $1 if $l =~ /<<-?\s*[\x27"]?([A-Za-z_][A-Za-z0-9_]*)/;
    (my $L = $l) =~ s/&?\d*>>?\s*(?:&\d+|&-|\/dev\/null\b)//g;
    push @out, $extract_redirs->($L);
    # Split on unquoted separators so quotes containing ; or | do not corrupt target args
    my @segs; my ($cur, $sq, $llen) = ("", "", length($L));
    for (my $i = 0; $i < $llen; $i++) {
      my $ch = substr($L, $i, 1);
      if ($sq eq "") {
        if ($ch eq "\\") { $cur .= substr($L, $i, 2); $i++ if $i + 1 < $llen; }
        elsif (substr($L, $i, 2) eq "\$\x27") { $sq = "\$\x27"; $cur .= "\$\x27"; $i++; }
        elsif ($ch eq "\x27" || $ch eq "\"") { $sq = $ch; $cur .= $ch; }
        elsif (substr($L, $i, 2) eq "\$(") { push @segs, $cur if $cur =~ /\S/; $cur = ""; $i++; }
        elsif ($ch =~ /[;&|\x60()]/) { push @segs, $cur if $cur =~ /\S/; $cur = ""; }
        else { $cur .= $ch; }
      } elsif ($sq eq "\x27") {
        $cur .= $ch; $sq = "" if $ch eq "\x27";
      } else {
        $cur .= $ch;
        if ($ch eq "\\") { $cur .= substr($L, ++$i, 1) if $i + 1 < $llen; }
        elsif ($ch eq ($sq eq "\"" ? "\"" : "\x27")) { $sq = ""; }
      }
    }
    push @segs, $cur if $cur =~ /\S/;
    for my $seg (@segs) {
      my @w; my ($t, $in, $tq) = ("", 0, "");
      my $slen = length($seg);
      for (my $i = 0; $i < $slen; $i++) {
        my $ch = substr($seg, $i, 1);
        if ($tq eq "") {
          if ($ch =~ /\s/) { push @w, $t if $in; $t = ""; $in = 0; }
          elsif (substr($seg, $i, 2) eq "\$\x27") { $tq = "\$\x27"; $in = 1; $i++; }
          elsif ($ch eq "\x27" || $ch eq "\"") { $tq = $ch; $in = 1; }
          elsif ($ch eq "\\") { $t .= substr($seg, ++$i, 1) if $i + 1 < $slen; $in = 1; }
          elsif ($ch =~ /[<>]/) { push @w, $t if $in; $t = ""; $in = 0; $i++ while $i + 1 < $slen && substr($seg, $i + 1, 1) =~ /[<>|&]/; }
          else { $t .= $ch; $in = 1; }
        } elsif ($tq eq "\x27") {
          if ($ch eq "\x27") { $tq = ""; } else { $t .= $ch; }
        } else {
          if ($ch eq "\\") { $t .= substr($seg, ++$i, 1) if $i + 1 < $slen; }
          elsif ($ch eq ($tq eq "\"" ? "\"" : "\x27")) { $tq = ""; }
          else { $t .= $ch; }
        }
      }
      push @w, $t if $in;
      shift @w while @w && $w[0] =~ /^(?:[A-Za-z_][A-Za-z0-9_]*=.*|env|sudo|command|exec|nohup|time)$/;
      next unless @w; (my $cmd = shift @w) =~ s{.*/}{};
      my @args = grep { $_ ne "" && !/^-/ } @w; my $inpl = grep { /^-[A-Za-z]*i/ || /^--in-place/ } @w;
      if    ($cmd eq "tee") { push @out, map { $norm->($_) } @args }
      elsif ($cmd =~ /^g?(?:sed|perl)$/ && $inpl) { push @out, "SUBST", ($args[-1] ? $norm->($args[-1]) : ()) }
      elsif ($cmd =~ /^(?:cp|mv|install|rsync|ln)$/) { push @out, "SUBST", $norm->($args[-1]) if @args }
      elsif ($cmd eq "yq" && $inpl) { push @out, $norm->($args[-1]) if @args }
      elsif ($cmd eq "git" && @args && $args[0] =~ /^(?:checkout|restore)$/) { push @out, "SUBST", map { $norm->($_) } @args[1 .. $#args] }
      elsif ($cmd =~ /^(?:truncate|sponge)$/) { push @out, map { $norm->($_) } @args }
      elsif ($cmd eq "dd") { for my $a (@args) { (my $v = $a) =~ s/^of=//; push @out, $norm->($v); } }
      elsif ($cmd =~ /^(?:python3?|node|ruby|deno|bun)$/) { push @out, "SCRIPT" }
    }
  }
  print "$_\n" for @out;
' < "$GB_TMP/cmd")" || deny "command inspection write-target parser failed unexpectedly (exit $?)"
if re '(?:^|[^`A-Za-z])CONFIRMED:' "$c" && re "$writes" "$c_w"; then
  # Skip only when write_targets is non-empty and exclusively targets non-Markdown code files (e.g. TS/Java enum CONFIRMED:)
  if [ -z "$write_targets" ] || re '(?mi)(\.md$|^SCRIPT$)' "$write_targets"; then
    ask "writing 'CONFIRMED:' from the shell — only a human confirms an assumption: $cmd_disp"
  fi
fi
# a task file (by path, or by its TASK-NNN-*.md name from inside .agent/tasks) rewritten from the shell: a field that drops gates
# (size/template/type — a deleted line has no value: sed '/^template:/d'), or any in-place edit / copy over it, which can rewrite one
if re '(?m)(^|/)\.agent/tasks/[^\n]*\.md$|(^|/)TASK-[0-9]+-[^/\n]*\.md$' "$write_targets" \
   && { re '(?:^|[^A-Za-z_])(size|template|type):' "$c" || re '(?m)^SUBST$' "$write_targets"; }; then
  ask "changing a task file's size:, template: or type: from the shell — a smaller size, an older template or a non-feature type drops gates (plan approval, test plan); the human decides: $cmd_disp"
fi
re '(?m)^SCRIPT$' "$write_targets" && re '\.agent/tasks/' "$c" && re '(?:^|[^A-Za-z_])(size|template|type):' "$c" \
  && ask "changing a task file's size:, template: or type: from a script — it can drop gates (plan approval, test plan); the human decides: $cmd_disp"
# the gate switches (plan_gate, require_plan_approval, checkpoint_max_loc, size budgets) live in project.yaml: an Edit asks, so does the shell
if re '(?m)(^|/)\.agent/project\.yaml$|^project\.yaml$' "$write_targets" && re '\.agent' "$c" \
   || { re '(?m)^SCRIPT$' "$write_targets" && re '\.agent/project\.yaml' "$c"; }; then
  ask "changing .agent/project.yaml from the shell — it holds the lint/test commands, protected branches and the gate switches: $cmd_disp"
fi
# MCP server configs control external tools & permissions: writing them from the shell asks
if re '(?m)(^|/)\.mcp\.json$|(^|/)\.agent/mcp\.json$|(^|/)\.codex/config\.toml$|(^|/)\.agents/plugins/[^/\n]+/mcp_config\.json$' "$write_targets" \
   || { re '(?m)^SCRIPT$' "$write_targets" && re '(\.mcp\.json|\.agent/mcp\.json|\.codex/config\.toml|\.agents/plugins/[^/\s]+/mcp_config\.json)' "$c"; }; then
  ask "changing MCP config from the shell — it controls external tool servers and permissions: $cmd_disp"
fi
if re 'plan_approved:\s*[^\s\x27\x22]' "$c" && re "$writes" "$c_w"; then
  if [ -z "$write_targets" ] || re '(?mi)(\.md$|^SCRIPT$)' "$write_targets"; then
    ask "writing 'plan_approved:' from the shell — only a human approves the plan (.agent/scripts/kit-task plan-ok <TASK-ID>): $cmd_disp"
  fi
fi
if re '(?i)status:\s*[\\"\x27]*(accepted|rejected)' "$c" && re "$writes" "$c_w"; then
  if [ -z "$write_targets" ] || re '(?mi)(\.md$|^SCRIPT$)' "$write_targets"; then
    ask "setting an ADR status from the shell — only a human decides (.agent/scripts/kit-adr accept|reject <NNNN>): $cmd_disp"
  fi
fi

exit 0
