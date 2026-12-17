#!/usr/bin/env bash
# PreToolUse(Bash) guardrail. Blocks: bypassing git hooks, pushing/forcing protected branches,
# destroying work outside kit-task, reading/committing secrets, pipe-to-shell, and asks before deploys.
source "$(dirname "$0")/_hooklib.sh"

cmd="$(json_get tool_input.command)"
[ -z "$cmd" ] && exit 0
c="$(printf '%s' "$cmd" | tr '\n' ' ')"
set -f   # no glob expansion when tokenizing the command

# Heredoc bodies the agent writes as DATA — a doc written with cat/tee, a python script that edits a doc — name sudo, .env or
# kit-adr in prose, and that is not a command. Only ONE narrow shape is relaxed; anything else is checked as a whole, as before:
#   [cd <dir> &&] cat > <file> <<'EOF' | tee [-a] <file> <<'EOF' | cat <<'EOF' > <file>   → the body is data (dropped)
#   [cd <dir> &&] python3|node|ruby|perl - <<'EOF'                                       → the body is code (hd_view code)
# with a QUOTED delimiter (bash expands nothing in the body), the heredoc opened on the first line and closed on the last
# (nothing runs after it — writing a script and running it is two commands, and stays strict).
# hd_view cmd → what to check as shell; hd_view code → an interpreter body, checked with its own rules below.
hd_view() {
  MODE="$1" C="$cmd" perl -e '
    my ($mode, $c) = @ENV{qw(MODE C)};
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
  '
}
c_cmd="$(hd_view cmd)"; c_cmd_nl="$(hd_view cmd_nl)"; c_code="$(hd_view code)"

# Commands routed through this repo's kit scripts are trusted (only single commands with no unquoted metacharacters/redirections).
is_trusted_kit_cmd() {
  CMD="$cmd" PDIR="$PROJECT_DIR" perl -MCwd=realpath -e '
    my $c = $ENV{CMD};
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
  '
}
# a decision is the human's, however the command is spelled (./, bash …, quotes, env vars, a wrapper): ask before the trusted-kit shortcut
if C="$c_cmd" CODE="$c_code" perl -e '
  my $q = $ENV{C};
  # an interpreter body (python3 - <<EOF) runs kit-adr from a string: subprocess.run(["kit-adr", …]), os.system("… kit-adr accept 3")
  exit 0 if $ENV{CODE} =~ /[\x27\x22]\s*(?:\S*\/)?kit-adr\b|\bkit-adr\s+(?:accept|reject)\b/;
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
'; then
  ask "recording a decision (kit-adr) — only the human accepts or rejects an ADR; approve only if they asked for it: $cmd"
fi
# the plan approval is the human's: kit-task plan-ok from the agent always asks, however it is spelled (./, bash …, quotes)
if C="$c" perl -e '
  my $q = $ENV{C}; $q =~ s/\\//g; $q =~ s/\$[\x27\x22]|[\x27\x22]//g;
  for my $seg (split /[;&|\n()\x60]+/, $q) {   # a backtick starts a command too: echo `kit-task plan-ok` runs it
    next if $seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:cat|less|more|head|tail|ls|grep|egrep|rg|wc|file|stat|diff|bat|echo|printf)\b/;
    exit 0 if $seg =~ /(?:^|[\s\/])kit-task\s+plan-ok\b/;   # the subcommand itself — a message that mentions plan-ok is not one
    # …or plan-ok as the first argument of whatever runs ($K plan-ok, kit-tas? plan-ok): the script name need not be spelled out
    exit 0 if $seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:(?:env|bash|sh|zsh|command|exec|nohup)\s+)*\S+\s+plan-ok(?:\s|$)/;
  }
  exit 1;
'; then
  ask "approving a task plan (kit-task plan-ok) — Allow = YOU approve the plan, after reading §1–§4 of the task file. Deny if you have not said yes to it: $cmd"
fi
# promoting to the personal Obsidian vault requires human approval (kit-kb promote)
if C="$c_cmd" CODE="$c_code" perl -e '
  my $q = $ENV{C};
  exit 0 if $ENV{CODE} =~ /[\x27\x22]\s*(?:\S*\/)?kit-kb\b[^\n]*\bpromote\b|\bkit-kb\s+promote\b/;
  $q =~ s/\\//g;
  $q =~ s/\$[\x27\x22]|[\x27\x22]//g;
  $q =~ s/&?\d*>>?\s*(?:&\d+|&-|\/dev\/null\b)//g;
  for my $seg (split /[;&|\n()\x60]+/, $q) {
    next unless $seg =~ /\bkit-kb\b/;
    next if $seg =~ /^\s*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:cat|less|more|head|tail|ls|grep|egrep|rg|wc|file|stat|diff|bat|echo|printf|sed\s+-n)\b/;
    exit 0 if $seg =~ /(?:^|[\s\/])kit-kb\s+promote(?:\s|$)/;
  }
  exit 1;
'; then
  ask "promoting a note to the personal knowledge vault (kit-kb promote) — write to the vault only with the human'\''s OK: $cmd"
fi
is_trusted_kit_cmd && exit 0

# Unquoted view of $c_cmd (character-level state machine so \" / \'\'' outside quotes never mask shell ops; heredoc data excluded)
unquoted_c="$(C="$c_cmd" perl -e '
  my $s = $ENV{C};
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
')"

has_guard_redir() {
  C="$c_cmd" perl -e '
    my $s = $ENV{C};
    my ($q, $len) = ("", length($s));
    my ($cur, $has, $expect) = ("", 0, 0);
    my $guard = qr{(?i)(\.agent/hooks|\.agent/githooks|\.agent/scripts|\.githooks|\.claude/settings[^ ]*\.json|\.agents/hooks\.json|\.codex/hooks\.json|\.gemini/settings\.json)};
    my $norm = sub {
      my $w = shift;
      1 while $w =~ s{/(?:\./)+}{/}g;
      $w =~ s{^\./}{};
      1 while $w =~ s{([^/]+/\.\./)}{ $1 eq "../" ? "../" : "" }eg;
      return $w;
    };
    my $flush = sub {
      if ($has) {
        if ($expect) { exit 0 if $norm->($cur) =~ $guard; $expect = 0; }
        $cur = ""; $has = 0;
      }
    };
    for (my $i = 0; $i < $len; $i++) {
      my $ch = substr($s, $i, 1);
      if ($q eq "") {
        if (substr($s, $i, 2) eq "\$'\''") { $q = "\$'\''"; $has = 1; $i++; }
        elsif ($ch eq "'\''" || $ch eq "\"") { $q = $ch; $has = 1; }
        elsif ($ch eq "\\") {
          if ($i + 1 < $len) { $cur .= substr($s, ++$i, 1); }
          $has = 1;
        } elsif ($ch =~ /\s|[;|&]/) {
          $flush->();
          $expect = 0 if $ch =~ /[;|&]/;
        } elsif ($ch eq ">") {
          $flush->();
          $i++ while $i + 1 < $len && substr($s, $i + 1, 1) =~ /[>|&]/;
          $expect = 1;
        } else {
          $cur .= $ch; $has = 1;
        }
      } elsif ($q eq "'\''") {
        if ($ch eq "'\''") { $q = ""; } else { $cur .= $ch; }
      } else {
        if ($ch eq "\\") { $cur .= substr($s, ++$i, 1) if $i + 1 < $len; }
        elsif ($ch eq ($q eq "\"" ? "\"" : "'\''")) { $q = ""; }
        else { $cur .= $ch; }
      }
    }
    $flush->();
    exit 1;
  '
}

# 1) Never bypass hooks / guardrails
re '--no-verify\b' "$c_cmd" && deny "--no-verify bypasses quality/secret hooks" "fix the reported problem, then commit normally"
re 'core\.hooksPath' "$c_cmd" && deny "changing core.hooksPath disables git hooks"
re '\b(HUSKY|KIT_SKIP[A-Z_]*|KIT_ALLOW[A-Z_]*|KIT_RELEASE_PREP|SKIP)=' "$c_cmd" && deny "skipping hooks via env vars is not allowed"
has_guard_mut() {
  C="$c_cmd_nl" CODE="$c_code" perl -e '
    my $guard = qr{(?i)(\.agent/hooks|\.agent/githooks|\.agent/scripts|\.githooks|\.claude/settings[^ \x27"\n]*\.json|\.agents/hooks\.json|\.codex/hooks\.json|\.gemini/settings\.json)};
    my $mut = qr{(?:^|[\s;&|()])(?:rm|mv|cp|chmod|truncate|ln|tee|install|sponge|dd|shred|unlink)\b|(?:^|[\s;&|()])g?(?:sed|perl)\s+(?:-\S+\s+)*(?:-[A-Za-z]*i|--in-place\b)|(?:^|[\s;&|()])[gm]?awk\s+(?:-\S+\s+)*-i\s*inplace\b};
    if ($ENV{CODE} =~ $guard && $ENV{CODE} =~ /\b(open|write|unlink|remove|rename|chmod|rmtree|replace|write_text|write_bytes|copy|move|Path)\b/i) {
      exit 0;
    }
    my $s = $ENV{C};
    my ($seg, $q, $n) = ("", "", length($s));
    my @segs;
    for (my $i = 0; $i < $n; $i++) {
      my $ch = substr($s, $i, 1);
      if ($q eq "") {
        if ($ch eq "\\") { $seg .= substr($s, $i, 2); $i++ if $i + 1 < $n; next }
        if ($ch eq "\x27" || $ch eq "\"") { $q = $ch; $seg .= $ch; next }
        if ($ch =~ /[;|&()\n]/) { push @segs, $seg if $seg =~ /\S/; $seg = ""; next }
        $seg .= $ch; next;
      }
      $seg .= $ch;
      if ($q eq "\"" && $ch eq "\\") { $seg .= substr($s, ++$i, 1) if $i + 1 < $n; next }
      $q = "" if $ch eq $q;
    }
    push @segs, $seg if $seg =~ /\S/;
    for my $g (@segs) {
      next unless $g =~ $guard;
      if ($g =~ $mut) {
        # allow running .agent/scripts/kit-* when it is merely argv[0], not a target of a mutator
        my @w = ($g =~ /(\S+)/g);
        shift @w while @w && $w[0] =~ /^(?:[A-Za-z_][A-Za-z0-9_]*=.*|env|command|exec|nohup|time)$/;
        next if @w && $w[0] =~ m{(?:^|/)\.agent/scripts/kit-[a-z-]+$};
        exit 0;
      }
    }
    exit 1;
  '
}
if has_guard_redir || has_guard_mut; then
  deny "guardrail files can only be changed by a human"
fi

# 2) Protected branches: no push, no force, no history rewrite (wrapper/subshell/cd/global-flag aware git parser; heredoc data excluded, newlines preserved)
git_info="$(CMD="$c_cmd_nl" perl -e '
  my %needs_arg = map { $_ => 1 } qw(-c -C --git-dir --work-tree --namespace --super-prefix --config-env --exec-path);
  sub join_dir {
    my ($base, $add) = @_;
    return $base if !defined $add || $add eq "";
    return $add if $add =~ m{^/} || !defined $base || $base eq "";
    return "$base/$add";
  }
  sub scan_shell {
    my ($s, $depth, $init_dir) = @_;
    return if $depth > 5;
    my $cur_dir = $init_dir // "";
    my @dir_stack;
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
      if ($kind eq "LP") { push @dir_stack, $cur_dir; next LINE; }
      if ($kind eq "RP") { $cur_dir = pop(@dir_stack) // "" if @dir_stack; next LINE; }
      if ($kind eq "SUB") { scan_shell($item->[1], $depth + 1, $cur_dir); next LINE; }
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
          shift @toks;
          while (@toks && $toks[0] =~ /^-[A-Za-z]+$/) { shift @toks; }
          shift @toks if @toks && $toks[0] eq "--";
          if (@toks && $toks[0] ne "" && $toks[0] ne "-" && $toks[0] !~ /^[~\$]/) {
            $cur_dir = join_dir($cur_dir, $toks[0]);
          }
          next LINE;
        }
        if ($toks[0] =~ m{^(?:.*/)?env$}) {
          shift @toks;
          while (@toks) {
            if ($toks[0] eq "--") { shift @toks; last; }
            if ($toks[0] eq "-C" && @toks > 1) {
              shift @toks; my $d = shift @toks;
              $wrap_dir = join_dir($wrap_dir, $d);
              next;
            }
            if ($toks[0] =~ /^--chdir=(.+)$/) {
              my $d = $1; shift @toks;
              $wrap_dir = join_dir($wrap_dir, $d);
              next;
            }
            if ($toks[0] eq "-u" && @toks > 1) { splice @toks, 0, 2; next; }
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
          scan_shell(join(" ", @toks), $depth + 1, $cur_dir) if @toks;
          next LINE;
        }
        if ($toks[0] =~ m{^(?:.*/)?(?:ba|z|da|k|a)?sh$}) {
          shift @toks;
          while (@toks) {
            my $f = shift @toks;
            if ($f =~ /^-[A-Za-z]*c$/ && @toks) { scan_shell($toks[0], $depth + 1, $cur_dir); next LINE; }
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
  scan_shell($ENV{CMD}, 0, "");
')"

while IFS=$'\x1f' read -r gsub gdir gitdir gargs; do
  [ -n "${gsub:-}" ] || continue
  target_dir="$PROJECT_DIR"
  if [ -n "$gdir" ]; then
    case "$gdir" in /*) target_dir="$gdir" ;; *) target_dir="$PROJECT_DIR/$gdir" ;; esac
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
c_sec="$(C="$c_cmd_nl" perl -e '
  my $s = $ENV{C};
  # split on unquoted command separators so each segment is evaluated on its own
  my ($seg, $q, $n) = ("", "", length($s));
  my @segs;
  for (my $i = 0; $i < $n; $i++) {
    my $ch = substr($s, $i, 1);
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
  my @out;
  for my $g (@segs) {
    my $t = $g;
    if ($t =~ /^\s*(?:git(?:\s+-\S+(?:\s+\S+)?)*\s+(?:commit|tag))\b/) {
      $t =~ s/(?:^|\s)(?:-m|--message)(?:=|\s+)(?:"(?:[^"\\]|\\.)*"|\x27[^\x27]*\x27)/ /g;
    } elsif ($t =~ /^\s*(?:echo|printf)\b/ && $t !~ /[<>`]/ && $t !~ /\$\(/) {
      $t =~ s/\x27[^\x27]*\x27/ /g;
      $t =~ s/"(?:[^"\\]|\\.)*"/ /g;
    }
    push @out, $t;
  }
  print join(" ; ", @out);
')"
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
  C="$c_cmd_nl" perl -e '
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
        # strip leading wrappers / env assignments
        1 while $g =~ s/^(?:[A-Za-z_][A-Za-z0-9_]*=(?:"(?:[^"\\]|\\.)*"|\x27[^\x27]*\x27|\S*)\s+|(?:!|then|do|else|elif|nohup|command|exec|time|env(?:\s+-\S+(?:\s+\S+)?)*|timeout\s+\S+|xargs(?:\s+-\S+)*)\s+)//;
        return 1 if $g =~ m{^(?:[\x27"]?(?:\/[^\s\x27"]*\/)?sudo[\x27"]?)(?:\s|$)};
        if ($g =~ m{^(?:\/[^\s]*\/)?(?:ba|z|da|k|a)?sh\s+-[A-Za-z]*c\s+(?:"((?:[^"\\]|\\.)*)"|\x27([^\x27]*)\x27)}) {
          return 1 if check_s($1 // $2, $d + 1);
        }
        if ($g =~ /^eval\s+(.*)$/) { return 1 if check_s($1, $d + 1); }
      }
      return 0;
    }
    exit(check_s($ENV{C}, 0) ? 0 : 1);
  '
}
{ has_sudo_cmd || re '(?:^|[\s\x27"\x60;&|(\[,])sudo(?:[\x27"\x60]|\s+[-A-Za-z0-9_./$])' "$c_code"; } && deny "sudo is not allowed for the agent"
re '\bchmod\s+(-R\s+)?777\b' "$c_cmd" && deny "chmod 777 is insecure"

# 5) Deploy / publish / infra changes → a human must approve
# Strip quoted prose inside pure echo/printf/git commit -m so docs/commit subjects mentioning prod/DROP TABLE/deploy do not false-ask
c_exec="$c_sec"
deploy='\b(terraform\s+(apply|destroy|import|state\s+rm)|kubectl\s+(apply|delete|scale|rollout|patch|edit|create|replace|drain)|helm\s+(install|upgrade|uninstall|rollback)|docker\s+push|npm\s+publish|yarn\s+publish|pnpm\s+publish|mvn\s+\S*\s*deploy|gradlew?\s+\S*publish|cargo\s+publish|twine\s+upload|gh\s+release\s+create|glab\s+release\s+create|vercel\s+.*--prod|netlify\s+deploy\s+.*--prod|firebase\s+deploy|fly(ctl)?\s+deploy|serverless\s+deploy|aws\s+\S+\s+(delete|terminate|put-secret|update-secret|rm)|gcloud\s+.*\s(delete|deploy)|az\s+.*\s(delete|deploy)|psql\s+.*(prod|production)|DROP\s+(TABLE|DATABASE)|TRUNCATE\s+TABLE)'
# 6) Data: production targets/warehouses need a human
re '(--target[= ]+(prod|production)\b|\b(dbt|sqlmesh)\b.*\bprod(uction)?\b|airflow\s+(dags\s+(trigger|backfill|delete)|tasks\s+clear))' "$c_exec" \
  && ask "data command against production / scheduler state: $cmd"

# 7) Local docker is fine via kit-run/kit-compose (dev); staging/prod mutations or destroying data/images need a human
norm_c="$(printf '%s' "$c_exec" | tr -d "\"'\\\\")"   # tr gets "'\\ — a lone trailing \ makes GNU tr warn on stderr
def_cenv="$(cfg_hook compose_default_env)"; def_cenv="${def_cenv:-dev}"
if re '\b(kit-compose|docker(-compose|\s+compose))\b.*\b(up|down|restart|stop|rm|exec|pull|create|start|kill|build|run)\b' "$norm_c"; then
  # -p / --project-name / COMPOSE_PROJECT_NAME select the stack exactly as --env does, and the rename warning in
  # kit-compose and kit-doctor hands out `docker compose -p <project>-prod down` as the remediation to run
  if re '((--env|--profile)([= ]|\s+)+(staging|prod|production)\b|KIT_ENV=(staging|prod|production)\b|(-f|--file|--env-file|-p|--project-name)([= ]|\s+)*[^ ]*(staging|prod|production)[^ ]*|COMPOSE_PROJECT_NAME=[^ ]*(staging|prod|production)[^ ]*)' "$norm_c"; then
    ask "docker compose mutation targeting staging/production: $cmd"
  elif ! re '((--env|--profile)([= ]|\s+)+dev\b|KIT_ENV=dev\b)' "$norm_c" && re '^(staging|prod|production)$' "$def_cenv"; then
    ask "docker compose mutation with compose_default_env='$def_cenv': $cmd"
  fi
elif re '\bkit-run\b.*\b(up|down|restart)\b' "$norm_c"; then
  if re 'KIT_ENV=(staging|prod|production)\b' "$norm_c" || re '^(staging|prod|production)$' "$def_cenv"; then
    ask "kit-run docker mutation targeting staging/production: $cmd"
  fi
fi
re '\b(kit-compose|docker(-compose|\s+compose)?)\b.*\bdown\b.*\s(-v|--volumes)\b|\bdocker\s+(volume\s+(rm|prune)|system\s+prune|image\s+prune|rmi)\b' "$norm_c" \
  && ask "destroys local Docker data/images: $cmd"
extra="$(cfg_hook ask_commands_extra)"
re "(?i)$deploy" "$c_exec" && ask "deploy/publish/infra/destructive-data command: $cmd"
[ -n "$extra" ] && re "$extra" "$c_exec" && ask "project rule (ask_commands_extra): $cmd"

# 8) Decisions belong to the human — the same rule guard-files applies to Edit/Write, for writes from the shell
writes='(>|\btee\b|\bsed\b[^|;&\n]*\s(-[0-9a-zA-Z]*i|--in-place\b)|\bperl\b[^|;&\n]*\s(-[0-9a-zA-Z]*i|--in-place\b)|\b[gm]?awk\b[^|;&\n]*\s-i\s*inplace\b|\bsponge\b|\bdd\b[^|;&\n]*\bof=|\bpython3?\b|\bnode\b|\bruby\b|\bed\b|\bex\s)'
# fd plumbing (2>/dev/null, 2>&1, &>/dev/null) writes no file
c_w="$(C="$c" perl -e '$_ = $ENV{C}; s/&?\d*>>?\s*(?:&\d+|&-|\/dev\/null\b)//g; print')"
# The audit log is the record of what the agent did: rewriting, truncating or deleting it needs the human; reading is
# free. Only the pipeline segment that names the log decides, so `tail audit.jsonl | python3 -m json.tool` stays a read
# while `python3 -c "...audit.jsonl...write_text()"` — which needs no shell redirection at all — is asked about.
if W="$writes" C="$c_w" perl -e '
  my ($w, $s) = ($ENV{W}, $ENV{C});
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
'; then
  ask "changing or deleting the audit log (.agent/local/audit.jsonl) — read it with .agent/scripts/kit-audit: $cmd"
fi
# What a command writes to: redirect targets, tee, sed/perl -i, cp/mv/install/rsync destinations, yq -i, git checkout/restore
# paths (SUBST marks a rewrite: sed/perl -i, a copy or checkout over the file); SCRIPT for an interpreter (its target cannot be read). Heredoc bodies are data, not commands. Rough by design: it only
# decides whether to ASK, and errs towards the path the command names.
write_targets="$(C="$cmd" perl -e '
  my (@out, $hd);
  for my $l (split /\n/, $ENV{C}) {
    if (defined $hd) { $hd = undef if $l =~ /^\s*\Q$hd\E\s*$/; next }
    $hd = $1 if $l =~ /<<-?\s*[\x27"]?([A-Za-z_][A-Za-z0-9_]*)/;
    (my $L = $l) =~ s/&?\d*>>?\s*(?:&\d+|&-|\/dev\/null\b)//g;
    for my $seg (split /[;&|\x60]+|\$\(|\(/, $L) {
      while ($seg =~ /(?:^|[^<0-9&>])\d*>>?\|?\s*([^\s;&|<>()]+)/g) { push @out, $1 }
      my @w = ($seg =~ /(\S+)/g); s/^[\x27"]+|[\x27"]+$//g for @w;
      shift @w while @w && $w[0] =~ /^(?:[A-Za-z_][A-Za-z0-9_]*=.*|env|sudo|command|exec|nohup|time)$/;
      next unless @w; (my $cmd = shift @w) =~ s{.*/}{};
      my @args = grep { $_ ne "" && !/^-/ } @w; my $inpl = grep { /^-[A-Za-z]*i/ || /^--in-place/ } @w;
      if    ($cmd eq "tee") { push @out, @args }
      elsif ($cmd =~ /^g?(?:sed|perl)$/ && $inpl) { push @out, "SUBST", ($args[-1] // ()) }
      elsif ($cmd =~ /^(?:cp|mv|install|rsync|ln)$/) { push @out, "SUBST", $args[-1] if @args }
      elsif ($cmd eq "yq" && $inpl) { push @out, $args[-1] if @args }
      elsif ($cmd eq "git" && @args && $args[0] =~ /^(?:checkout|restore)$/) { push @out, "SUBST", @args[1 .. $#args] }
      elsif ($cmd =~ /^(?:truncate|dd|sponge)$/) { push @out, @args }
      elsif ($cmd =~ /^(?:python3?|node|ruby|deno|bun)$/) { push @out, "SCRIPT" }
    }
  }
  print "$_\n" for @out;
')"
if re '(?:^|[^`A-Za-z])CONFIRMED:' "$c" && re "$writes" "$c_w"; then
  # Skip only when write_targets is non-empty and exclusively targets non-Markdown code files (e.g. TS/Java enum CONFIRMED:)
  if [ -z "$write_targets" ] || re '(?mi)(\.md$|^SCRIPT$)' "$write_targets"; then
    ask "writing 'CONFIRMED:' from the shell — only a human confirms an assumption: $cmd"
  fi
fi
# a task file (by path, or by its TASK-NNN-*.md name from inside .agent/tasks) rewritten from the shell: a field that drops gates
# (size/template/type — a deleted line has no value: sed '/^template:/d'), or any in-place edit / copy over it, which can rewrite one
if re '(?m)(^|/)\.agent/tasks/[^\n]*\.md$|(^|/)TASK-[0-9]+-[^/\n]*\.md$' "$write_targets" \
   && { re '(?:^|[^A-Za-z_])(size|template|type):' "$c" || re '(?m)^SUBST$' "$write_targets"; }; then
  ask "changing a task file's size:, template: or type: from the shell — a smaller size, an older template or a non-feature type drops gates (plan approval, test plan); the human decides: $cmd"
fi
re '(?m)^SCRIPT$' "$write_targets" && re '\.agent/tasks/' "$c" && re '(?:^|[^A-Za-z_])(size|template|type):' "$c" \
  && ask "changing a task file's size:, template: or type: from a script — it can drop gates (plan approval, test plan); the human decides: $cmd"
# the gate switches (plan_gate, require_plan_approval, checkpoint_max_loc, size budgets) live in project.yaml: an Edit asks, so does the shell
if re '(?m)(^|/)\.agent/project\.yaml$|^project\.yaml$' "$write_targets" && re '\.agent' "$c" \
   || { re '(?m)^SCRIPT$' "$write_targets" && re '\.agent/project\.yaml' "$c"; }; then
  ask "changing .agent/project.yaml from the shell — it holds the lint/test commands, protected branches and the gate switches: $cmd"
fi
# MCP server configs control external tools & permissions: writing them from the shell asks
if re '(?m)(^|/)\.mcp\.json$|(^|/)\.agent/mcp\.json$|(^|/)\.codex/config\.toml$|(^|/)\.agents/plugins/[^/\n]+/mcp_config\.json$' "$write_targets" \
   || { re '(?m)^SCRIPT$' "$write_targets" && re '(\.mcp\.json|\.agent/mcp\.json|\.codex/config\.toml|\.agents/plugins/[^/\s]+/mcp_config\.json)' "$c"; }; then
  ask "changing MCP config from the shell — it controls external tool servers and permissions: $cmd"
fi
if re 'plan_approved:\s*[^\s\x27\x22]' "$c" && re "$writes" "$c_w"; then
  if [ -z "$write_targets" ] || re '(?mi)(\.md$|^SCRIPT$)' "$write_targets"; then
    ask "writing 'plan_approved:' from the shell — only a human approves the plan (.agent/scripts/kit-task plan-ok <TASK-ID>): $cmd"
  fi
fi
if re '(?i)status:\s*[\\"\x27]*(accepted|rejected)' "$c" && re "$writes" "$c_w"; then
  if [ -z "$write_targets" ] || re '(?mi)(\.md$|^SCRIPT$)' "$write_targets"; then
    ask "setting an ADR status from the shell — only a human decides (.agent/scripts/kit-adr accept|reject <NNNN>): $cmd"
  fi
fi

exit 0
