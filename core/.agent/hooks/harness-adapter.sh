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
RAW_FILE="$(mktemp)"
INV_FILE="$(mktemp)"
trap 'rm -f "$RAW_FILE" "$INV_FILE"' EXIT
cat > "$RAW_FILE"

# Emit strict native JSON for the requested harness/event (Perl JSON::PP guarantees valid UTF-8 JSON;
# reason is passed on stdin to avoid Linux MAX_ARG_STRLEN env limits).
emit_json() {
  local mode="$1" reason="${2:-}"
  printf '%s' "$reason" | H="$HARNESS" E="$EVENT" M="$mode" perl -MJSON::PP -MEncode=decode_utf8 -e '
    local $/;
    my $raw_r = <STDIN> // "";
    my ($h, $e, $m, $r) = map { decode_utf8($_ // "") } ($ENV{H}, $ENV{E}, $ENV{M}, $raw_r);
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
PROJ_DIR="$(DEF="$DEFAULT_PROJ" perl -MJSON::PP -e '
  local $/; my $raw = <STDIN> // "";
  my $d = eval { JSON::PP->new->decode($raw) };
  my $p = "";
  if (ref $d eq "HASH") {
    if (defined $d->{cwd} && !ref $d->{cwd} && $d->{cwd} ne "" && -d $d->{cwd}) { $p = $d->{cwd}; }
    elsif (ref $d->{workspacePaths} eq "ARRAY" && @{$d->{workspacePaths}} && -d $d->{workspacePaths}[0]) { $p = $d->{workspacePaths}[0]; }
  }
  $p = $ENV{DEF} if $p eq "";
  print $p;
' < "$RAW_FILE" 2>/dev/null || printf '%s' "$DEFAULT_PROJ")"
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
  stop_payload="$(perl -MJSON::PP -e '
    local $/; my $raw = <STDIN> // "";
    my $d = eval { JSON::PP->new->decode($raw) };
    my $active = 0;
    if (ref $d eq "HASH") {
      $active = 1 if $d->{continuationActive} || $d->{stop_hook_active};
    }
    print JSON::PP->new->encode({ stop_hook_active => ($active ? JSON::PP::true : JSON::PP::false) });
  ' < "$RAW_FILE" 2>/dev/null || printf '{"stop_hook_active":false}')"
  out="$(printf '%s' "$stop_payload" | "$HOOK_DIR/stop-gate.sh" 2>/dev/null || true)"
  parsed="$(printf '%s' "$out" | perl -MJSON::PP -e '
    local $/; my $raw = <STDIN> // "";
    my $d = eval { JSON::PP->new->decode($raw) };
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
# Payload is read from stdin (< "$RAW_FILE") to avoid Linux MAX_ARG_STRLEN (128 KiB) env limits.
# Launch or JSON parse failures fail CLOSED (deny) on PreToolUse; allow is emitted only when normalization succeeds.
norm_rc=0
H="$HARNESS" E="$EVENT" PDIR="$PROJ_DIR" perl -MCwd=realpath -MJSON::PP -e '
  local $/; my $raw = <STDIN> // "";
  my $d = eval { JSON::PP->new->decode($raw) };
  exit 2 unless ref $d eq "HASH";
  my ($h, $ev) = @ENV{qw(H E)};
  my ($tname, $args, $sid) = ("", {}, "");
  my $raw_cwd = (defined $d->{cwd} && !ref $d->{cwd} && $d->{cwd} ne "") ? $d->{cwd} : "";
  my $pdir = $ENV{PDIR} // "";
  my $norm_dir = sub {
    my $dir = shift // "";
    return "" if $dir eq "";
    my $r = realpath($dir);
    $dir = $r if defined $r;
    $dir =~ s{/+$}{};
    return ($^O eq "darwin") ? lc($dir) : $dir;
  };
  my $cwd_differs = ($raw_cwd ne "" && $norm_dir->($raw_cwd) ne $norm_dir->($pdir)) ? 1 : 0;
  my $resolve_paths = sub {
    my ($fp) = @_;
    return ($fp) if $fp eq "" || $fp =~ m{^/} || !$cwd_differs;
    my $cwd_fp = "$raw_cwd/$fp";
    if ($ev eq "PostToolUse") {
      return (-e $cwd_fp) ? ($cwd_fp) : ($fp);
    }
    my @out = ($cwd_fp);
    if (!-e $cwd_fp || ($pdir ne "" && -e "$pdir/$fp")) {
      push @out, $fp;
    }
    return @out;
  };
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
  # Forward effective execution directory (tool_input workdir/Cwd/cwd/dir_path/directory or payload cwd)
  # when provided by the harness so guard-bash checks the execution directory rather than only the session root.
  # Note: Codex CLI 0.144.1-0.164.0 strips exec_command.workdir from PreToolUse payloads; git pre-commit/pre-push
  # hooks in .agent/githooks/ remain the defense-in-depth gate for protected branches in that case.
  if ($lc =~ /^(?:run_command|run_shell_command|bash|shell|shell_command|exec_command|local_shell)$/) {
    if ($ev eq "PreToolUse") {
      my $cmd = $args->{CommandLine} // $args->{command} // $args->{cmd} // "";
      $cmd = join(" ", @$cmd) if ref $cmd eq "ARRAY";
      my $wd = $args->{workdir} // $args->{Cwd} // $args->{cwd} // $args->{dir_path} // $args->{directory} // "";
      $wd = "" if ref $wd;
      if ($wd eq "" && $raw_cwd ne "") {
        $wd = $raw_cwd;
      } elsif ($wd ne "" && $wd !~ m{^/} && $raw_cwd ne "") {
        $wd = "$raw_cwd/$wd";
      }
      if ($cmd ne "") {
        my $cin = { command => "$cmd" };
        $cin->{workdir} = "$wd" if $wd ne "";
        $emit->("guard-bash.sh", "Bash", $cin);
      }
    }
    exit 0;
  }
  # File read tools
  if ($lc =~ /^(?:read_file|view_file|view_file_outline|view_code_item|read)$/) {
    if ($ev eq "PreToolUse") {
      my $fp = $args->{Path} // $args->{AbsolutePath} // $args->{File} // $args->{file_path} // $args->{absolute_path} // $args->{path} // "";
      if ($fp ne "") {
        $emit->("guard-files.sh", "Read", { file_path => "$_" }) for $resolve_paths->("$fp");
      }
    }
    exit 0;
  }
  if ($lc eq "read_many_files") {
    if ($ev eq "PreToolUse") {
      my $ps = $args->{paths} // $args->{include} // [];
      $ps = [$ps] unless ref $ps eq "ARRAY";
      for my $fp (@$ps) {
        if (defined $fp && !ref $fp && $fp ne "") {
          $emit->("guard-files.sh", "Read", { file_path => "$_" }) for $resolve_paths->("$fp");
        }
      }
    }
    exit 0;
  }
  # Search / directory listing tools
  if ($lc =~ /^(?:grep_search|find_by_name|list_dir|list_directory|glob|grep)$/) {
    if ($ev eq "PreToolUse") {
      my $dp = $args->{SearchPath} // $args->{SearchDirectory} // $args->{DirectoryPath} // $args->{Path} // $args->{dir_path} // $args->{directory} // $args->{path} // "";
      if ($dp ne "") {
        my $gt = ($lc =~ /glob|find/ ? "Glob" : "Grep");
        $emit->("guard-files.sh", $gt, { path => "$_" }) for $resolve_paths->("$dp");
      }
    }
    exit 0;
  }
  # File write tools
  if ($lc =~ /^(?:write_file|write_to_file|write)$/) {
    my $fp = $args->{Path} // $args->{TargetFile} // $args->{file_path} // $args->{absolute_path} // $args->{path} // "";
    my $ct = $args->{Content} // $args->{CodeContent} // $args->{content} // "";
    if ($fp ne "") {
      my $sc = ($ev eq "PostToolUse" ? "post-edit.sh" : "guard-files.sh");
      $emit->($sc, "Write", { file_path => "$_", content => "$ct" }) for $resolve_paths->("$fp");
    }
    exit 0;
  }
  # File edit / replace tools
  if ($lc =~ /^(?:edit_file|replace|replace_file_content|multi_replace_file_content|edit|multiedit)$/) {
    my $fp = $args->{Path} // $args->{TargetFile} // $args->{file_path} // $args->{absolute_path} // $args->{path} // "";
    exit 0 unless $fp ne "";
    if ($ev eq "PostToolUse") {
      $emit->("post-edit.sh", "Edit", { file_path => "$_" }) for $resolve_paths->("$fp");
      exit 0;
    }
    for my $rfp ($resolve_paths->("$fp")) {
      if (ref $args->{Edits} eq "ARRAY") {
        my @ed = map { { old_string => ($_->{Target} // ""), new_string => ($_->{Replacement} // "") } } @{$args->{Edits}};
        $emit->("guard-files.sh", "MultiEdit", { file_path => $rfp, edits => \@ed });
      } elsif (ref $args->{ReplacementChunks} eq "ARRAY") {
        my @ed = map { { old_string => ($_->{TargetContent} // ""), new_string => ($_->{ReplacementContent} // "") } } @{$args->{ReplacementChunks}};
        $emit->("guard-files.sh", "MultiEdit", { file_path => $rfp, edits => \@ed });
      } elsif (ref $args->{edits} eq "ARRAY") {
        $emit->("guard-files.sh", "MultiEdit", { file_path => $rfp, edits => $args->{edits} });
      } else {
        my $os = $args->{Target} // $args->{TargetContent} // $args->{old_string} // "";
        my $ns = $args->{Replacement} // $args->{ReplacementContent} // $args->{new_string} // "";
        $emit->("guard-files.sh", "Edit", { file_path => $rfp, old_string => "$os", new_string => "$ns" });
      }
    }
    exit 0;
  }
  # Codex apply_patch: read native tool_input.command first (with patch/input/content fallbacks),
  # extract Add/Update/Delete File headers and "*** Move to:" destinations, and reconstruct
  # hunk before/after text so guard-files applies the same path, frontmatter, and approval rules as direct Edit/Write.
  if ($lc eq "apply_patch") {
    my $patch = $args->{command} // $args->{patch} // $args->{input} // $args->{content} // "";
    $patch = join("\n", @$patch) if ref $patch eq "ARRAY";
    my @ops;
    my $cur_op;
    for my $line (split /\r?\n/, $patch) {
      last if $line =~ /^\*\*\*\s+End\s+Patch\s*$/;
      next if $line =~ /^\*\*\*\s+Begin\s+Patch\s*$/;
      if ($line =~ /^\*\*\*\s+(Add|Update|Delete)\s+File:\s+(.+)$/) {
        my ($kind, $fp) = ($1, $2);
        $fp =~ s/^\s+|\s+$//g;
        push @ops, $cur_op if $cur_op;
        $cur_op = { kind => $kind, path => $fp, move_to => undef, lines => [] };
      } elsif ($cur_op && $cur_op->{kind} eq "Update" && !@{$cur_op->{lines}}
               && $line =~ /^\*\*\*\s+Move\s+to:\s+(.+)$/) {
        my $dest = $1; $dest =~ s/^\s+|\s+$//g;
        $cur_op->{move_to} = $dest if $dest ne "";
      } elsif ($cur_op) {
        next if $line =~ /^\*\*\*\s+End\s+of\s+File\s*$/;
        push @{$cur_op->{lines}}, $line;
      }
    }
    push @ops, $cur_op if $cur_op;
    exit 3 if $ev eq "PreToolUse" && !@ops;
    for my $op (@ops) {
      my $fp = $op->{path};
      next if $fp eq "";
      if ($ev eq "PostToolUse") {
        my $target = (defined $op->{move_to} && $op->{move_to} ne "") ? $op->{move_to} : $fp;
        $emit->("post-edit.sh", ($op->{kind} eq "Add" ? "Write" : "Edit"), { file_path => $_ }) for $resolve_paths->($target);
        next;
      }
      if ($op->{kind} eq "Add") {
        my @body;
        for my $l (@{$op->{lines}}) {
          if ($l =~ /^\+(.*)$/) { push @body, $1; }
          elsif ($l ne "")      { push @body, $l; }
        }
        my $content = @body ? (join("\n", @body) . "\n") : "";
        $emit->("guard-files.sh", "Write", { file_path => $_, content => $content }) for $resolve_paths->($fp);
      } elsif ($op->{kind} eq "Delete") {
        $emit->("guard-files.sh", "Write", { file_path => $_, content => "" }) for $resolve_paths->($fp);
      } else {
        pop @{$op->{lines}} while @{$op->{lines}} && $op->{lines}[-1] eq "";
        my (@edits, @h_old, @h_new, $in_hunk);
        my $flush_hunk = sub {
          return unless $in_hunk && (@h_old || @h_new);
          push @edits, { old_string => join("\n", @h_old), new_string => join("\n", @h_new) };
          @h_old = (); @h_new = ();
        };
        for my $l (@{$op->{lines}}) {
          if ($l =~ /^@@/) {
            $flush_hunk->();
            $in_hunk = 1;
            next;
          }
          $in_hunk = 1 unless $in_hunk;
          if ($l =~ /^ (.*)$/)     { push @h_old, $1; push @h_new, $1; }
          elsif ($l =~ /^-(.*)$/)  { push @h_old, $1; }
          elsif ($l =~ /^\+(.*)$/) { push @h_new, $1; }
          elsif ($l eq "")         { push @h_old, ""; push @h_new, ""; }
        }
        $flush_hunk->();
        if (defined $op->{move_to} && $op->{move_to} ne "") {
          $emit->("guard-files.sh", "Write", { file_path => $_, content => "" }) for $resolve_paths->($fp);
          my $src_abs = ($fp =~ m{^/}) ? $fp
            : ($cwd_differs && -e "$raw_cwd/$fp") ? "$raw_cwd/$fp"
            : ($pdir ne "" ? "$pdir/$fp" : $fp);
          my ($src_txt, $has_src) = ("", 0);
          if (open my $sfh, "<", $src_abs) { local $/; $src_txt = <$sfh> // ""; close $sfh; $has_src = 1; }
          my ($dest_txt, $sim_ok) = ($src_txt, $has_src);
          for my $e (@edits) {
            my ($os, $ns) = ($e->{old_string}, $e->{new_string});
            next unless $sim_ok;
            if ($os eq "") {
              if ($ns ne "") { $dest_txt .= ($dest_txt =~ /\n\z/ ? "" : "\n") . $ns; }
            } else {
              my $pos = index($dest_txt, $os);
              if ($pos >= 0) { substr($dest_txt, $pos, length($os)) = $ns; }
              else { $sim_ok = 0; }
            }
          }
          if (!$sim_ok) {
            $dest_txt = join("\n", map { $_->{new_string} } @edits);
            $dest_txt .= "\n" if $dest_txt ne "";
          }
          $emit->("guard-files.sh", "Write", { file_path => $_, content => $dest_txt }) for $resolve_paths->($op->{move_to});
        } else {
          for my $rfp ($resolve_paths->($fp)) {
            if (!@edits) {
              $emit->("guard-files.sh", "Edit", { file_path => $rfp, old_string => "", new_string => "" });
            } elsif (@edits == 1) {
              $emit->("guard-files.sh", "Edit", { file_path => $rfp, old_string => $edits[0]{old_string}, new_string => $edits[0]{new_string} });
            } else {
              $emit->("guard-files.sh", "MultiEdit", { file_path => $rfp, edits => \@edits });
            }
          }
        }
      }
    }
    exit 0;
  }
' < "$RAW_FILE" > "$INV_FILE" 2>/dev/null || norm_rc=$?

if [ "$norm_rc" -ne 0 ]; then
  if [ "$EVENT" = "PreToolUse" ]; then
    if [ "$norm_rc" -eq 3 ]; then
      emit_json deny "agent-kit guardrail: apply_patch payload has no recognizable file operations"
    else
      emit_json deny "agent-kit guardrail: hook normalizer failed to parse tool payload (exit $norm_rc)"
    fi
  else
    emit_json allow
  fi
  exit 0
fi

if [ ! -s "$INV_FILE" ]; then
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
    elif [ "$rc" -ne 0 ]; then
      emit_json deny "agent-kit guardrail hook ($script) failed unexpectedly (exit $rc)"
      exit 0
    elif [ -n "$out" ]; then
      ask_r="$(printf '%s' "$out" | perl -MJSON::PP -e '
        local $/; my $raw = <STDIN> // "";
        my $d = eval { JSON::PP->new->decode($raw) };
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
      blk_r="$(printf '%s' "$out" | perl -MJSON::PP -e '
        local $/; my $raw = <STDIN> // "";
        my $d = eval { JSON::PP->new->decode($raw) };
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
done < "$INV_FILE"

emit_json "$final_mode" "$final_reason"
exit 0
