#!/usr/bin/env bash
# harness-adapter.sh — strict-JSON multi-harness adapter for shared agent-kit runtime hooks.
# Usage:
#   harness-adapter.sh --harness <antigravity|gemini|codex> --event <SessionStart|PreToolUse|PostToolUse|Stop>
# Reads native hook JSON from stdin, invokes the shared core hooks (guard-bash.sh, guard-files.sh,
# guard-mcp.sh, post-edit.sh, stop-gate.sh, session-start.sh), and emits STRICT native JSON on stdout.
# Never writes stray non-JSON text to stdout; always exits 0 on structured JSON responses so harnesses
# that fail-open on non-zero exit (Antigravity workspace hooks, Gemini CLI) honor deny/ask decisions.
set -u

HARNESS=""
EVENT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --harness) HARNESS="${2:-}"; shift 2 ;;
    --event)   EVENT="${2:-}"; shift 2 ;;
    -h|--help)
      echo "usage: harness-adapter.sh --harness <antigravity|gemini|codex> --event <SessionStart|PreToolUse|PostToolUse|Stop>" >&2
      exit 0 ;;
    *) shift ;;
  esac
done

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DEFAULT_PROJ="$(cd "$HOOK_DIR/../.." && pwd -P)"
RAW_IN="$(cat)"

# Emit strict native JSON for the requested harness/event (Perl JSON::PP guarantees valid UTF-8 JSON)
emit_json() {
  local mode="$1" reason="${2:-}"
  H="$HARNESS" E="$EVENT" M="$mode" R="$reason" perl -MJSON::PP -MEncode=decode_utf8 -e '
    my ($h, $e, $m, $r) = map { decode_utf8($_ // "") } @ENV{qw(H E M R)};
    my $j = JSON::PP->new->utf8->canonical;
    my $out = {};
    if ($e eq "SessionStart") {
      if ($h eq "antigravity") {
        $out = ($r =~ /\S/) ? { injectSteps => [ { systemMessage => { systemMessage => $r } } ] } : {};
      } else {
        $out = ($r =~ /\S/) ? { systemMessage => $r } : {};
      }
    } elsif ($e eq "PreToolUse") {
      if ($h eq "antigravity") {
        $out = ($m eq "allow") ? { decision => "allow" } : { decision => $m, reason => $r };
      } elsif ($h eq "gemini") {
        if ($m eq "allow") { $out = { decision => "allow" }; }
        elsif ($m eq "ask") { $out = { decision => "ask", systemMessage => $r }; }
        else { $out = { decision => "deny", reason => $r }; }
      } elsif ($h eq "codex") {
        if ($m eq "allow") {
          $out = { hookSpecificOutput => { hookEventName => "PreToolUse", permissionDecision => "allow" } };
        } else {
          my $msg = ($m eq "ask") ? "Human approval required: $r" : $r;
          $out = { hookSpecificOutput => { hookEventName => "PreToolUse", permissionDecision => "deny", permissionDecisionReason => $msg } };
        }
      }
    } elsif ($e eq "PostToolUse") {
      if ($h eq "antigravity") {
        $out = ($m eq "block" && $r =~ /\S/) ? { overwriteResult => "Edit succeeded, but agent-kit post-edit check failed:\n$r" } : {};
      } elsif ($h eq "gemini") {
        $out = ($m eq "block" && $r =~ /\S/) ? { decision => "deny", reason => $r } : {};
      } else {
        $out = ($m eq "block" && $r =~ /\S/) ? { systemMessage => $r } : {};
      }
    } elsif ($e eq "Stop") {
      if ($h eq "antigravity") {
        $out = ($m eq "block") ? { decision => "continue", reason => $r } : { decision => "allow" };
      } else {
        $out = ($m eq "block") ? { decision => "block", reason => $r } : {};
      }
    }
    print $j->encode($out), "\n";
  '
}

case "$HARNESS" in antigravity|gemini|codex) ;; *) emit_json allow; exit 0 ;; esac
case "$EVENT" in SessionStart|PreToolUse|PostToolUse|Stop) ;; *) emit_json allow; exit 0 ;; esac

# Resolve project root from hook payload (cwd / workspacePaths[0]) or fallback to repo containing .agent/hooks
PROJ_DIR="$(RAW="$RAW_IN" DEF="$DEFAULT_PROJ" perl -MJSON::PP -e '
  my $d = eval { JSON::PP->new->decode($ENV{RAW}) };
  my $p = "";
  if (ref $d eq "HASH") {
    if (defined $d->{cwd} && !ref $d->{cwd} && $d->{cwd} ne "" && -d $d->{cwd}) { $p = $d->{cwd}; }
    elsif (ref $d->{workspacePaths} eq "ARRAY" && @{$d->{workspacePaths}} && -d $d->{workspacePaths}[0]) { $p = $d->{workspacePaths}[0]; }
  }
  $p = $ENV{DEF} if $p eq "";
  print $p;
' 2>/dev/null || printf '%s' "$DEFAULT_PROJ")"
if [ ! -d "$PROJ_DIR/.agent" ] && [ -d "$DEFAULT_PROJ/.agent" ]; then
  PROJ_DIR="$DEFAULT_PROJ"
fi
export CLAUDE_PROJECT_DIR="$PROJ_DIR"

# ---- SessionStart ----
if [ "$EVENT" = "SessionStart" ]; then
  if [ -x "$HOOK_DIR/session-start.sh" ]; then
    msg="$(printf '{"source":"startup"}' | "$HOOK_DIR/session-start.sh" 2>/dev/null || true)"
    emit_json allow "$msg"
  else
    emit_json allow ""
  fi
  exit 0
fi

# ---- Stop ----
if [ "$EVENT" = "Stop" ]; then
  if [ ! -x "$HOOK_DIR/stop-gate.sh" ]; then
    emit_json allow; exit 0
  fi
  stop_payload="$(RAW="$RAW_IN" perl -MJSON::PP -e '
    my $d = eval { JSON::PP->new->decode($ENV{RAW}) };
    my $active = 0;
    if (ref $d eq "HASH") {
      $active = 1 if $d->{continuationActive} || $d->{stop_hook_active};
    }
    print JSON::PP->new->encode({ stop_hook_active => ($active ? JSON::PP::true : JSON::PP::false) });
  ' 2>/dev/null || printf '{"stop_hook_active":false}')"
  out="$(printf '%s' "$stop_payload" | "$HOOK_DIR/stop-gate.sh" 2>/dev/null || true)"
  parsed="$(OUT="$out" perl -MJSON::PP -e '
    my $d = eval { JSON::PP->new->decode($ENV{OUT}) };
    if (ref $d eq "HASH" && ($d->{decision} // "") eq "block") {
      print "block\n", ($d->{reason} // "stop gate failed");
    }
  ' 2>/dev/null || true)"
  if [ -n "$parsed" ]; then
    reason="$(printf '%s' "$parsed" | tail -n +2)"
    emit_json block "$reason"
  else
    emit_json allow
  fi
  exit 0
fi

# ---- PreToolUse / PostToolUse: normalize native payload into 1..N canonical Claude-format invocations ----
# Each line output: "<hook_script>\t<canonical_json>"
# Multiple lines occur only when a tool accepts multiple file paths (e.g., Gemini read_many_files).
invocations="$(H="$HARNESS" E="$EVENT" RAW="$RAW_IN" perl -MJSON::PP -e '
  my $d = eval { JSON::PP->new->decode($ENV{RAW}) };
  exit 0 unless ref $d eq "HASH";
  my ($h, $ev) = @ENV{qw(H E)};
  my ($tname, $args, $sid) = ("", {}, "");
  if ($h eq "antigravity") {
    my $tc = (ref $d->{toolCall} eq "HASH") ? $d->{toolCall} : {};
    $tname = $tc->{name} // $d->{tool_name} // "";
    $args  = (ref $tc->{args} eq "HASH") ? $tc->{args} : ((ref $d->{tool_input} eq "HASH") ? $d->{tool_input} : {});
    $sid   = $d->{conversationId} // $d->{session_id} // "";
  } else {
    $tname = $d->{tool_name} // "";
    $args  = (ref $d->{tool_input} eq "HASH") ? $d->{tool_input} : {};
    $sid   = $d->{session_id} // "";
  }
  exit 0 unless $tname ne "";
  my $j = JSON::PP->new->canonical;
  my $emit = sub {
    my ($script, $ctool, $cin) = @_;
    my %p = (tool_name => $ctool, tool_input => $cin);
    $p{session_id} = $sid if $sid ne "";
    print "$script\t", $j->encode(\%p), "\n";
  };

  my $lc = lc $tname;
  # MCP tools (covers both mcp__* and single-underscore mcp_*)
  if ($lc =~ /^mcp_/) {
    $emit->("guard-mcp.sh", $tname, $args) if $ev eq "PreToolUse";
    exit 0;
  }
  # Shell / Bash execution tools
  if ($lc =~ /^(?:run_command|run_shell_command|bash|shell|shell_command|exec_command|local_shell)$/) {
    if ($ev eq "PreToolUse") {
      my $cmd = $args->{CommandLine} // $args->{command} // $args->{cmd} // "";
      $cmd = join(" ", @$cmd) if ref $cmd eq "ARRAY";
      $emit->("guard-bash.sh", "Bash", { command => "$cmd" }) if $cmd ne "";
    }
    exit 0;
  }
  # File read tools
  if ($lc =~ /^(?:read_file|view_file|view_file_outline|view_code_item|read)$/) {
    if ($ev eq "PreToolUse") {
      my $fp = $args->{Path} // $args->{AbsolutePath} // $args->{File} // $args->{file_path} // $args->{absolute_path} // $args->{path} // "";
      $emit->("guard-files.sh", "Read", { file_path => "$fp" }) if $fp ne "";
    }
    exit 0;
  }
  if ($lc eq "read_many_files") {
    if ($ev eq "PreToolUse") {
      my $ps = $args->{paths} // $args->{include} // [];
      $ps = [$ps] unless ref $ps eq "ARRAY";
      for my $fp (@$ps) {
        $emit->("guard-files.sh", "Read", { file_path => "$fp" }) if defined $fp && !ref $fp && $fp ne "";
      }
    }
    exit 0;
  }
  # Search / directory listing tools
  if ($lc =~ /^(?:grep_search|find_by_name|list_dir|list_directory|glob|grep)$/) {
    if ($ev eq "PreToolUse") {
      my $dp = $args->{SearchPath} // $args->{SearchDirectory} // $args->{DirectoryPath} // $args->{Path} // $args->{dir_path} // $args->{directory} // $args->{path} // "";
      $emit->("guard-files.sh", ($lc =~ /glob|find/ ? "Glob" : "Grep"), { path => "$dp" }) if $dp ne "";
    }
    exit 0;
  }
  # File write tools
  if ($lc =~ /^(?:write_file|write_to_file|write)$/) {
    my $fp = $args->{Path} // $args->{TargetFile} // $args->{file_path} // $args->{absolute_path} // $args->{path} // "";
    my $ct = $args->{Content} // $args->{CodeContent} // $args->{content} // "";
    if ($fp ne "") {
      $emit->(($ev eq "PostToolUse" ? "post-edit.sh" : "guard-files.sh"), "Write", { file_path => "$fp", content => "$ct" });
    }
    exit 0;
  }
  # File edit / replace tools
  if ($lc =~ /^(?:edit_file|replace|replace_file_content|multi_replace_file_content|edit|multiedit)$/) {
    my $fp = $args->{Path} // $args->{TargetFile} // $args->{file_path} // $args->{absolute_path} // $args->{path} // "";
    exit 0 unless $fp ne "";
    if ($ev eq "PostToolUse") {
      $emit->("post-edit.sh", "Edit", { file_path => "$fp" });
      exit 0;
    }
    if (ref $args->{Edits} eq "ARRAY") {
      my @ed = map { { old_string => ($_->{Target} // ""), new_string => ($_->{Replacement} // "") } } @{$args->{Edits}};
      $emit->("guard-files.sh", "MultiEdit", { file_path => "$fp", edits => \@ed });
    } elsif (ref $args->{ReplacementChunks} eq "ARRAY") {
      my @ed = map { { old_string => ($_->{TargetContent} // ""), new_string => ($_->{ReplacementContent} // "") } } @{$args->{ReplacementChunks}};
      $emit->("guard-files.sh", "MultiEdit", { file_path => "$fp", edits => \@ed });
    } elsif (ref $args->{edits} eq "ARRAY") {
      $emit->("guard-files.sh", "MultiEdit", { file_path => "$fp", edits => $args->{edits} });
    } else {
      my $os = $args->{Target} // $args->{TargetContent} // $args->{old_string} // "";
      my $ns = $args->{Replacement} // $args->{ReplacementContent} // $args->{new_string} // "";
      $emit->("guard-files.sh", "Edit", { file_path => "$fp", old_string => "$os", new_string => "$ns" });
    }
    exit 0;
  }
  # Codex apply_patch: extract target file paths from "*** Update File: <path>" / "*** Add File: <path>" / "*** Delete File: <path>"
  if ($lc eq "apply_patch") {
    my $patch = $args->{patch} // $args->{input} // $args->{content} // "";
    my %seen;
    while ($patch =~ /^\*\*\*\s+(?:Update|Add|Delete)\s+File:\s+([^\r\n]+)/mg) {
      my $fp = $1; $fp =~ s/^\s+|\s+$//g;
      next if $fp eq "" || $seen{$fp}++;
      $emit->(($ev eq "PostToolUse" ? "post-edit.sh" : "guard-files.sh"), "Edit", { file_path => $fp, old_string => "", new_string => $patch });
    }
    exit 0;
  }
' 2>/dev/null || true)"

if [ -z "$invocations" ]; then
  emit_json allow
  exit 0
fi

# Run normalized invocations in sequence; first deny wins, else first ask/block wins
final_mode="allow"
final_reason=""
while IFS=$'\t' read -r script payload; do
  [ -n "$script" ] || continue
  hook_path="$HOOK_DIR/$script"
  [ -x "$hook_path" ] || continue
  tmp_out="$(mktemp)"
  tmp_err="$(mktemp)"
  rc=0
  printf '%s' "$payload" | "$hook_path" >"$tmp_out" 2>"$tmp_err" || rc=$?
  out="$(cat "$tmp_out")"; err="$(cat "$tmp_err")"
  rm -f "$tmp_out" "$tmp_err"

  if [ "$EVENT" = "PreToolUse" ]; then
    if [ "$rc" -eq 2 ]; then
      reason="$(printf '%s' "$err" | sed -e 's/[[:space:]]*$//' | tr '\n' ' ' | sed -e 's/  */ /g')"
      [ -n "$reason" ] || reason="blocked by agent-kit guardrail ($script)"
      emit_json deny "$reason"
      exit 0
    elif [ "$rc" -eq 0 ] && [ -n "$out" ]; then
      ask_r="$(OUT="$out" perl -MJSON::PP -e '
        my $d = eval { JSON::PP->new->decode($ENV{OUT}) };
        if (ref $d eq "HASH" && ref $d->{hookSpecificOutput} eq "HASH"
            && ($d->{hookSpecificOutput}{permissionDecision} // "") eq "ask") {
          print $d->{hookSpecificOutput}{permissionDecisionReason} // "requires human confirmation";
        }
      ' 2>/dev/null || true)"
      if [ -n "$ask_r" ] && [ "$final_mode" = "allow" ]; then
        final_mode="ask"
        final_reason="$ask_r"
      fi
    fi
  elif [ "$EVENT" = "PostToolUse" ]; then
    if [ -n "$out" ]; then
      blk_r="$(OUT="$out" perl -MJSON::PP -e '
        my $d = eval { JSON::PP->new->decode($ENV{OUT}) };
        if (ref $d eq "HASH" && ($d->{decision} // "") eq "block") {
          print $d->{reason} // "post-edit check failed";
        }
      ' 2>/dev/null || true)"
      if [ -n "$blk_r" ]; then
        final_mode="block"
        final_reason="${final_reason:+$final_reason
}$blk_r"
      fi
    fi
  fi
done <<< "$invocations"

emit_json "$final_mode" "$final_reason"
exit 0
