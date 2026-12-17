#!/usr/bin/env bash
# PreToolUse(Read|Edit|Write|MultiEdit|NotebookEdit|Grep|Glob) guardrail.
#  - secrets (.env, keys, credentials): never read or written by the agent
#  - guardrail files (hooks, git hooks, Claude settings, .git/): read-only for the agent
#  - CI workflows: editing needs human confirmation
source "$(dirname "$0")/_hooklib.sh"
shopt -u patsub_replacement 2>/dev/null || true

tool="$(json_get tool_name)"
p="$(json_get tool_input.file_path)"
[ -z "$p" ] && p="$(json_get tool_input.notebook_path)"
[ -z "$p" ] && p="$(json_get tool_input.path)"
[ -z "$p" ] && exit 0
rel="$(P="$p" BASE="$PROJECT_DIR" perl -MCwd=realpath -e '
  my $base = realpath($ENV{BASE}) // $ENV{BASE};
  $base =~ s{/+$}{};
  my $p = $ENV{P};
  $p = "$base/$p" unless $p =~ m{^/};
  my @seg = split m{/+}, $p;
  my @acc;
  my $hops = 0;
  while (@seg) {
    my $s = shift @seg;
    next if $s eq "" || $s eq ".";
    if ($s eq "..") { pop @acc if @acc; next; }
    push @acc, $s;
    my $cur = "/" . join("/", @acc);
    if (-l $cur) {
      last if ++$hops > 40;
      my $t = readlink($cur);
      if (defined $t) {
        pop @acc;
        @acc = () if $t =~ m{^/};
        unshift @seg, split(m{/+}, $t);
        next;
      }
    }
    if (-e $cur) {
      my $r = realpath($cur);
      if (defined $r) { $r =~ s{^/}{}; @acc = ($r eq "" ? () : split(m{/}, $r)); }
    }
  }
  my $abs = "/" . join("/", @acc);
  if ($abs eq $base) { print "."; }
  elsif ($abs =~ m{^\Q$base\E/(.*)$}i && $^O eq "darwin") { print $1; }
  elsif ($abs =~ m{^\Q$base\E/(.*)$}) { print $1; }
  else { print $abs; }
')"

secret='(?i)(^|/)\.env(\.(?!([^/]+\.)?(example|sample|template|dist)$)[^/]+)?$|\.(pem|key|p12|pfx|jks|keystore)$|(^|/)id_(rsa|ed25519|ecdsa|dsa)$|(^|/)\.aws/credentials$|(^|/)\.ssh(?:/|$)|(^|/)credentials(\.json)?$|service-account[^/]*\.json$|(^|/)secrets?(?:/|$)|\.tfstate(\.backup)?$|(^|/)\.(npmrc|pypirc|netrc)$'
if re "$secret" "$rel"; then
  deny "access to secret file '$rel'" "use .env.example for variable names; values are set by a human"
fi

case "$tool" in
  Edit|Write|MultiEdit|NotebookEdit)
    if re '(?i)^(\.agent/hooks(?:/|$)|\.agent/githooks(?:/|$)|\.agent/scripts(?:/|$)|\.githooks(?:/|$)|\.git(?:/|$)|\.claude/settings(\.local)?\.json$|\.agents/hooks\.json$|\.codex/hooks\.json$|\.gemini/settings\.json$)' "$rel"; then
      deny "guardrail file '$rel' is read-only for the agent" "describe the change; a human applies it"
    fi
    if re '(?i)^\.agent/local/audit\.jsonl' "$rel"; then
      deny "the audit log '$rel' is the record of what the agent did — it is append-only for the kit" "read it with .agent/scripts/kit-audit"
    fi
    if re '(?i)^(\.mcp\.json|\.agent/mcp\.json|\.codex/config\.toml|\.agents/plugins/[^/]+/mcp_config\.json)$' "$rel"; then
      ask "editing MCP config '$rel' (controls external tool servers and permissions)"
    fi
    if re '(?i)^(\.github/workflows/|\.gitlab-ci[^/]*\.ya?ml$|\.gitlab/ci/)' "$rel"; then
      ask "editing CI workflow '$rel' (can weaken quality gates)"
    fi
    if re '(?i)(^|/)(\.php-cs-fixer(\.dist)?\.php|phpstan\.neon(\.dist)?|deptrac\.ya?ml|pint\.json|eslint\.config\.[cm]?[jt]s|\.eslintrc[^/]*|\.prettierrc[^/]*|\.dependency-cruiser\.[cm]?js|ruff\.toml|mypy\.ini|\.importlinter|\.golangci\.ya?ml|rustfmt\.toml|clippy\.toml|deny\.toml|\.editorconfig|Directory\.Build\.props|checkstyle[^/]*\.xml|pmd[^/]*\.xml|spotbugs[^/]*\.xml|pom\.xml|tsconfig[^/]*\.json|vite\.config\.[cm]?[jt]s|vitest\.config\.[cm]?[jt]s|package\.json)$' "$rel"; then
      ask "editing quality-tool config '$rel' (must not weaken rules — needs an ADR if relaxing)"
    fi
    for rf in "$PROJECT_DIR"/.agent/plugins/*/guard-files.rules; do
      [ -f "$rf" ] || continue
      while IFS=$'\t' read -r act pat msg || [ -n "${act:-}${pat:-}${msg:-}" ]; do
        act="${act%$'\r'}"; pat="${pat%$'\r'}"; msg="${msg%$'\r'}"
        act="${act#"${act%%[![:space:]]*}"}"
        [ -n "$act" ] || continue
        case "$act" in '#'*) continue ;; esac
        [ -n "$pat" ] || continue
        if re "(?i)$pat" "$rel"; then
          msg="${msg//\$rel/$rel}"
          case "$act" in
            deny) deny "$msg" ;;
            ask)  ask "$msg" ;;
          esac
        fi
      done < "$rf"
    done
    if re '(?i)^\.agent/plugins/' "$rel"; then
      ask "editing plugin definition '$rel' (controls permissions, guards, or CI hooks)"
    fi
    if re '(?i)^(infra|deploy|k8s|helm|terraform)/' "$rel"; then
      ask "editing infrastructure/deployment code '$rel' (a human will review and apply it)"
    fi
    if re '(?i)^\.agent/rules/' "$rel"; then
      ask "editing project rules '$rel'"
    fi
    if re '(?i)^\.agent/project\.yaml$' "$rel"; then
      ask "editing .agent/project.yaml changes lint/test commands and protected branches"
    fi
    # Decisions belong to the human: the agent may not confirm its own assumption or accept / reject an ADR.
    # Compares the text the edit adds with the text it replaces (Write: with the file on disk), so moving or keeping an
    # existing CONFIRMED line, or editing an already-accepted ADR, does not ask.
    human="$(printf '%s' "$HOOK_INPUT" | F="$PROJECT_DIR/$rel" REL="$rel" perl -MJSON::PP -e '
      local $/; my $raw = <STDIN> // "";
      my $d = eval { JSON::PP->new->decode($raw) } or exit 0;
      my $t = $d->{tool_name} // ""; my $i = $d->{tool_input} // {}; my ($old, $new) = ("", "");
      my $disk = ""; if (open my $fh, "<", $ENV{F}) { local $/; $disk = <$fh> // "" }
      if ($t eq "Write") { $old = $disk; $new = $i->{content} // ""; }
      elsif ($t eq "Edit" || $t eq "MultiEdit") {
        my $edits = ($t eq "Edit") ? [$i] : ($i->{edits} // []);
        my ($sim, $ok) = ($disk, $disk ne "" ? 1 : 0);
        for my $e (@$edits) {
          my ($os, $ns) = ($e->{old_string} // "", $e->{new_string} // "");
          $old .= $os . "\n"; $new .= $ns . "\n";
          next unless $ok;
          if ($os eq "") {
            if ($ns ne "") { $sim .= ($sim =~ /\n\z/ ? "" : "\n") . $ns; }
          } elsif ($e->{replace_all}) {
            $sim =~ s/\Q$os\E/$ns/g or $ok = 0;
          } else {
            my $pos = index($sim, $os);
            if ($pos >= 0) { substr($sim, $pos, length($os)) = $ns } else { $ok = 0 }
          }
        }
        if ($ok) { $old = $disk; $new = $sim }
      }
      else { exit 0 }
      # multiset of the WHOLE lines that hold a CONFIRMED: (the question or table row it answers is part of the key, so
      # neither the answer nor what it answers can be swapped); whitespace and a checkbox tick are not changes
      my $confirmed = sub {   # comments explain the rule
        my $s = $_[0]; $s =~ s/<!--.*?-->//gs;
        my %cnt;
        for my $line (split /\n/, $s) {
          next unless $line =~ /(?:^|[^`A-Za-z])CONFIRMED:/;
          $line =~ s/\r$//; $line =~ s/^\s*([-*+]|\d+\.)\s+\[[ xX]\]\s*/$1 /; $line =~ s/\s*\|\s*/|/g; $line =~ s/\s+/ /g; $line =~ s/^ | $//g;
          $cnt{$line}++;
        }
        return \%cnt;
      };
      if ($ENV{REL} =~ /\.md$/i) {
        my ($oc, $nc) = ($confirmed->($old), $confirmed->($new));
        for my $k (keys %$nc) {
          if (($nc->{$k} // 0) > ($oc->{$k} // 0)) { print "confirm\n"; last }
        }
      }
      # the plan approval belongs to the human too (kit-task plan-ok writes it): a new or changed value asks
      my $pa = qr/^plan_approved:[ \t]*(\S.*?)\s*$/m;
      if ($new =~ $pa) { my $v = $1; print "plan\n" unless $old =~ /^plan_approved:[ \t]*\Q$v\E\s*$/m }
      # a task file whose size gets smaller or whose template gets older loses gates (plan approval, sub-sections): the human decides
      if ($ENV{REL} =~ m{(^|/)\.agent/tasks/[^/]+\.md$}i) {
        # Match kit-task fm_get (case-sensitive key, first matching line) and tpl_of/size_of parsing exactly:
        # kit-task strips from the first non-digit in template:, so quoting template: "4" drops to fallback template 2.
        my $tpl = sub {
          my ($v) = $_[0] =~ /^template:[ \t]*([^\n]*)$/m;
          return undef unless defined $v;
          return ($v =~ /^([0-9]+)/) ? $1 : undef;
        };
        my $sz = sub {
          my ($v) = $_[0] =~ /^size:[ \t]*([^\n]*)$/m;
          return undef unless defined $v;
          $v =~ s/[ \t]*#.*$//; $v =~ tr/ \r"//d; $v = uc $v;
          return ($v =~ /^([SML])$/) ? $1 : undef;
        };
        my $old_has_meta = ($old =~ /^(?:template|id|size|type|status):[ \t]*\S/m) ? 1 : 0;
        if ($old_has_meta) {
          my %rank = (S => 1, M => 2, L => 3);
          my ($os, $ns) = ($sz->($old), $sz->($new));
          print "lower size\n" if defined $os && (!defined $ns || $rank{$ns} < $rank{$os});
          my ($ot, $nt) = ($tpl->($old), $tpl->($new));
          print "lower template\n" if defined $ot && (!defined $nt || $nt < $ot);
          # feature, fix, refactor … carry plan approval, the full §3 and a test plan; docs/chore/spike do not
          my $fl = qr/^(?:feature|feat|bugfix|fix|hotfix|refactor)$/i;
          # read as kit-task task_type reads it: no "# comment", no quotes, case-insensitive — "Feature " stays a feature
          my $ty = sub { my ($v) = $_[0] =~ /^type:[ \t]*([^\n]*)$/m; return undef unless defined $v;
                         $v =~ s/\s+#.*$//; $v =~ s/^["\x27]//; $v =~ s/["\x27]\s*$//; $v =~ s/\s+$//; return lc $v };
          my ($oy, $ny) = ($ty->($old), $ty->($new));
          print "lower type\n" if defined $oy && $oy =~ $fl && !(defined $ny && $ny =~ $fl);
        } elsif ($ENV{REL} =~ m{(^|/)\.agent/tasks/TASK-[0-9]+[^/]*\.md$}i) {
          # a task file initialized directly (or after a placeholder write with no prior metadata) with downgraded/quoted template (< 4) or frontmatter omitting template: drops gates
          my $nt = $tpl->($new);
          print "lower template\n" if (defined $nt && $nt < 4) || (!defined $nt && $new =~ /^(?:template|id|size|type|status):[ \t]*\S/mi);
        }
      }
      my $dec = qr/^status:[ \t]*["\x27]?(accepted|rejected)\b/mi;
      if ($ENV{REL} =~ m{(^|/)docs/adr/[^/]+\.md$}i && $new =~ $dec) { my $s = lc $1; print "adr $s\n" unless $old =~ /^status:[ \t]*["\x27]?\Q$s\E\b/mi }
    ' 2>/dev/null || true)"
    case "$human" in
      *confirm*) ask "writing 'CONFIRMED:' in '$rel' — only a human confirms an assumption. Approve only if the human gave this answer (write who + date in it)" ;;
    esac
    # a second task file for an id that already has one: task_file reads only the first, so a new copy could replace the plan
    tid="$(printf '%s' "${rel##*/}" | sed -nE 's/^(TASK-[0-9]+)-.*\.md$/\1/p')"
    if [ -n "$tid" ] && [ "$tool" = Write ] && [ ! -e "$PROJECT_DIR/$rel" ] && case "$rel" in .agent/tasks/*) true ;; *) false ;; esac; then
      for other in "$PROJECT_DIR"/.agent/tasks/"$tid"-*.md; do
        [ -f "$other" ] && { ask "'$rel' would be a second file for $tid (it has ${other#"$PROJECT_DIR"/}) — kit-task reads only one; create tasks with .agent/scripts/kit-new task" ; break; }
      done
    fi
    case "$human" in
      *"lower size"*|*"lower template"*|*"lower type"*) ask "making task '$rel' smaller (size:), older (template:) or a non-feature type (type:) drops gates — plan approval, test plan, §3 sub-sections. Approve only if the human chose it" ;;
    esac
    case "$human" in
      *plan*) ask "writing 'plan_approved:' in '$rel' — only a human approves the plan: once they say yes, run .agent/scripts/kit-task plan-ok <TASK-ID> --by \"<name>\" (records who and when)" ;;
    esac
    case "$human" in
      *"adr "*) dec="${human##*adr }"; ask "marking ADR '$rel' as $dec — only a human decides. A human runs: .agent/scripts/kit-adr ${dec%ed} <NNNN> (records who and when)" ;;
    esac
    # Plan gate: code is written on a task branch, after the plan (§1–§3, ACs, test plan, the human's plan-ok) — kit-task plan-check
    # decides. It ASKS, never blocks: the human may let the agent go on. An approved ask is remembered for this session until the
    # plan's state changes (post-edit.sh records it once the edit really happened, so a refused edit asks again).
    pg="$(cfg_hook plan_gate)"
    if [ "${pg:-ask}" != off ] && [ "${rel#/}" = "$rel" ] && [ -x "$PROJECT_DIR/.agent/scripts/kit-task" ] \
       && ! re '(?i)\.md$|^(docs|\.agent|\.claude|\.agents)/' "$rel" && git -C "$PROJECT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
      if ! why="$(cd "$PROJECT_DIR" && .agent/scripts/kit-task plan-check "$rel" 2>&1)"; then
        key="$(json_get session_id)|$(git -C "$PROJECT_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null)|$(printf '%s' "$why" | cksum | cut -d' ' -f1)"
        if ! grep -qxF -- "$key" "$PROJECT_DIR/.agent/local/plan-gate.state" 2>/dev/null; then
          mkdir -p "$PROJECT_DIR/.agent/local" && printf '%s\t%s\n' "$key" "$rel" > "$PROJECT_DIR/.agent/local/plan-gate.pending"
          ask "plan gate — code before the plan is ready ('$rel'):
$(printf '%s\n' "$why" | sed 's/^/  - /')
Refuse, and the agent finishes the plan and stops for your review first. Approve only to let it edit code anyway
(asked again in this session when the plan's state changes)."
        fi
      fi
    fi
    ;;
esac
exit 0
