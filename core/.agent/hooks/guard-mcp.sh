#!/usr/bin/env bash
# PreToolUse(mcp__.*) guardrail.
#  - Blocks mutating / shell MCP tools (write/edit/replace/rename/delete/create_file/execute_shell/run_command/drop/insert/update)
#    unless explicitly allowlisted via KIT_MCP_ALLOW_WRITE (comma/space-separated tool names or prefix globs like mcp__foo__*).
#  - Blocks MCP tool arguments referencing secret paths (.env, keys, certs, credentials, .ssh, secrets/).
#  - Blocks DB query args containing DDL/DML keywords or non-localhost / staging / production connection targets.
source "$(dirname "$0")/_hooklib.sh"

tool="$(json_get tool_name)"
[ -n "$tool" ] || exit 0

# Allowlist check for mutating MCP tools: KIT_MCP_ALLOW_WRITE="mcp__srv__tool,mcp__other__*"
is_write_allowlisted() {
  local allow="${KIT_MCP_ALLOW_WRITE:-}" entry
  [ -n "$allow" ] || return 1
  local IFS=', '
  for entry in $allow; do
    [ -n "$entry" ] || continue
    case "$tool" in
      $entry) return 0 ;;
    esac
  done
  return 1
}

# 1) Block mutating / shell MCP tools so code edits stay routed through native Edit/Write + guard-files.sh + post-edit.sh
mut_hit="$(TOOL="$tool" perl -e '
  my $t = $ENV{TOOL};
  # Inspect the action suffix when tool follows mcp__<server>__<action>, else the whole name
  my $action = ($t =~ /^mcp__[^_]+(?:_[^_]+)*__(.+)$/i) ? $1 : $t;
  # Split camelCase into snake_case so writeFile / replaceSymbolBody / createTextFile match token boundaries cleanly
  $action =~ s/([a-z0-9])([A-Z])/$1_$2/g;
  my $lc = lc $action;
  if ($lc =~ /(?:^|[_.\-\/])(write|edit|replace|rename|delete|create(?:_[a-z0-9]+)?_(?:file|dir|directory)|move|remove_(?:file|dir|directory|lines|symbol|memory|project)|inline_symbol|apply_patch|patch_file|append_(?:file|to_file)|overwrite|truncate|unlink|chmod|chown|mkdir|execute_shell|execute_command|run_shell|run_command|exec_command|shell_command|shell_exec|local_shell|bash|repl|drop|insert|update)(?:[_.\-\/]|$)/) {
    print $1;
  } elsif ($lc =~ /^(?:mcp_serena_)?onboarding$/ || $action =~ /^onboarding$/i) {
    print "onboarding";
  }
')"
if [ -z "$mut_hit" ] && [ -d "$PROJECT_DIR/.agent/plugins" ]; then
  mut_hit="$(TOOL="$tool" PDIR="$PROJECT_DIR" perl -MJSON::PP -e '
    my $t = lc($ENV{TOOL} // "");
    for my $mf (glob("$ENV{PDIR}/.agent/plugins/*/mcp.meta.json")) {
      open my $fh, "<", $mf or next; local $/; my $meta = eval { JSON::PP->new->decode(<$fh>) }; close $fh;
      next unless ref $meta eq "HASH" && ref $meta->{deny_tools} eq "ARRAY" && @{$meta->{deny_tools}};
      (my $dir = $mf) =~ s{/mcp\.meta\.json$}{};
      my @srvs;
      if (open my $sfh, "<", "$dir/mcp.json") {
        local $/; my $mj = eval { JSON::PP->new->decode(<$sfh>) }; close $sfh;
        @srvs = keys %{$mj->{mcpServers}} if ref $mj eq "HASH" && ref $mj->{mcpServers} eq "HASH";
      }
      if (!@srvs && $dir =~ m{/([^/]+)$}) { @srvs = ($1); }
      for my $s (@srvs) {
        my $ls = lc $s;
        (my $ls_u = $ls) =~ tr/-/_/;
        for my $dt (@{$meta->{deny_tools}}) {
          next unless defined $dt && !ref $dt && $dt ne "";
          my $ldt = lc $dt;
          if ($t eq "mcp__${ls}__${ldt}" || $t eq "mcp__${ls_u}__${ldt}"
              || $t eq "mcp_${ls}_${ldt}" || $t eq "mcp_${ls_u}_${ldt}") {
            print "plugin deny_tools:$dt";
            exit 0;
          }
        }
      }
    }
  ' 2>/dev/null || true)"
fi
is_mut_tool=0
[ -n "$mut_hit" ] && is_mut_tool=1
if [ -n "$mut_hit" ] && ! is_write_allowlisted; then
  deny "mutating/shell MCP tool '$tool' (matched '$mut_hit') is blocked — route code edits through native Edit/Write so guard-files and post-edit run" \
    "use native Edit/Write/Bash tools, or allowlist explicitly via KIT_MCP_ALLOW_WRITE"
fi

# 2) Inspect all MCP tool_input arguments (recursive JSON walk) for secret paths, guardrail paths (if allowlisted mutator), DDL/DML SQL, and non-local DB targets (incl. KIT_DEV_DB_RO_URI env)
verdict="$(printf '%s' "$HOOK_INPUT" | TOOL="$tool" IS_MUT="$is_mut_tool" perl -MJSON::PP -e '
  local $/; my $raw = <STDIN> // "";
  my $d = eval { JSON::PP->new->decode($raw) } or exit 0;
  my $in = $d->{tool_input};
  my $tool = lc($ENV{TOOL} // "");
  my $is_mut = ($ENV{IS_MUT} // "0") eq "1" ? 1 : 0;
  my $is_db_tool = ($tool =~ /(?:postgres|pg|mysql|mariadb|sqlite|mssql|oracle|mongo|redis|sql|db)/) ? 1 : 0;

  my $secret = qr{(?i)(^|[/\s"'\''=])\.env(\.(?!([^/\s"'\'']+\.)?(example|sample|template|dist)(?=$|[\s"'\'';|&)]))[^/\s"'\'']+)?(?=$|[\s"'\'';|&)])|\.(pem|key|p12|pfx|jks|keystore)\b|(^|[/\s"'\''])id_(rsa|ed25519|ecdsa|dsa)\b|(^|[/\s"'\''])\.aws/credentials\b|(^|[/\s"'\''])\.ssh(?:/|$)|(^|[/\s"'\''])credentials(\.json)?\b|service-account[^/\s"'\'']*\.json\b|(^|[/\s"'\''])secrets?(?:/|$)|\.tfstate(\.backup)?\b|(^|[/\s"'\''])\.(npmrc|pypirc|netrc)\b};
  my $guard_path = qr{(?i)(^|[/\s"'\''])(?:\.agent/(?:hooks|githooks|scripts|local/audit\.jsonl)(?:/|$)|\.githooks(?:/|$)|\.git(?:/|$)|\.claude/settings(?:\.local)?\.json$|\.agents/hooks\.json$|\.codex/hooks\.json$|\.gemini/settings\.json$)};
  my $ddl_dml = qr{\b(INSERT|UPDATE|DELETE|MERGE|DROP|ALTER|TRUNCATE|GRANT|REVOKE|CREATE|COPY|VACUUM|ANALYZE|CLUSTER|REINDEX|REFRESH|CALL|DO|EXECUTE|PREPARE|DEALLOCATE|COMMIT|ROLLBACK|BEGIN|START|SET|RESET|LOCK|LISTEN|NOTIFY|UNLISTEN|DISCARD|LOAD|SECURITY|COMMENT|IMPORT)\b|\bFOR\s+(?:NO\s+KEY\s+)?(?:UPDATE|SHARE)\b}i;
  my $admin_fn = qr{\b(pg_read_file|pg_read_binary_file|pg_ls_dir|pg_stat_file|pg_terminate_backend|pg_cancel_backend|pg_reload_conf|lo_import|lo_export|dblink[a-z0-9_]*|set_config)\b}i;
  my $dsn_re  = qr{\b(postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|redis|rediss|amqp|amqps|mssql|sqlserver)://([^\s"'\''/\?#]*)([^\s"'\'']*)}i;
  my $local_host = qr{^(?:localhost|127\.0\.0\.1|0\.0\.0\.0|::1|\[::1\]|host\.docker\.internal)$}i;
  my $remote_env = qr{(?:staging|stage|prod|production|rds\.amazonaws\.com|supabase\.co|neon\.tech|cloudsql|database\.azure\.com|render\.com|fly\.dev)}i;

  my $norm_path = sub {
    my $s = shift;
    $s =~ s{\\}{/}g;
    1 while $s =~ s{/(?:\./)+}{/}g;
    $s =~ s{^\./}{};
    1 while $s =~ s{[^/\s]+/\.\./}{}g;
    return $s;
  };
  my $url_dec = sub {
    my $s = shift // "";
    $s =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
    return $s;
  };

  my @findings;
  my $check_dsn_str = sub {
    my ($v, $label) = @_;
    while ($v =~ /$dsn_re/g) {
      my ($auth, $tail) = ($2 // "", $3 // "");
      my $hostport = $auth;
      $hostport =~ s/^[^@]*@//;
      if ($v =~ $remote_env) {
        push @findings, "db_target\tnon-localhost or staging/production $label ($hostport) is blocked in MCP";
        return 1;
      }
      for my $entry (split /,/, $hostport) {
        $entry =~ s/^\s+|\s+$//g;
        next if $entry eq "";
        my $h = $entry;
        if ($h =~ /^(\[[^\]]+\])(?::\d*)?$/) { $h = $1; }
        else { $h =~ s/:\d*$//; }
        if ($h !~ $local_host) {
          push @findings, "db_target\tnon-localhost or staging/production $label ($h) is blocked in MCP";
          return 1;
        }
      }
      if ($tail =~ /\?([^#]*)/) {
        my $qs = $1;
        for my $pair (split /&/, $qs) {
          if ($pair =~ /^(?:host|hostaddr)=(.+)$/i) {
            my $qh = $url_dec->($1);
            for my $part (split /,/, $qh) {
              $part =~ s/^\s+|\s+$//g;
              next if $part eq "";
              if ($part !~ $local_host || $part =~ $remote_env) {
                push @findings, "db_target\tnon-localhost or staging/production $label query host ($part) is blocked in MCP";
                return 1;
              }
            }
          }
        }
      }
    }
    return 0;
  };

  # Validate parent-env KIT_DEV_DB_RO_URI (forwarded as DATABASE_URI to postgres-mcp) when a DB MCP tool runs
  if ($is_db_tool && defined $ENV{KIT_DEV_DB_RO_URI} && $ENV{KIT_DEV_DB_RO_URI} =~ /\S/) {
    my $eu = $ENV{KIT_DEV_DB_RO_URI};
    if (!$check_dsn_str->($eu, "KIT_DEV_DB_RO_URI")) {
      if ($eu =~ $remote_env) {
        push @findings, "db_target\tnon-localhost or staging/production KIT_DEV_DB_RO_URI is blocked in MCP";
      } else {
        while ($eu =~ /\b(?:host|hostaddr)\s*=\s*(?:\x27([^\x27]*)\x27|"([^"]*)"|([^\s&;]+))/gi) {
          my $ch = $1 // $2 // $3 // "";
          for my $part (split /,/, $ch) {
            $part =~ s/^\s+|\s+$//g;
            next if $part eq "";
            if ($part !~ $local_host || $part =~ $remote_env) {
              push @findings, "db_target\tnon-localhost or staging/production KIT_DEV_DB_RO_URI host ($part) is blocked in MCP";
              last;
            }
          }
          last if @findings;
        }
      }
    }
  }

  sub walk {
    my ($node, $key) = @_;
    return if @findings;
    my $r = ref $node;
    if ($r eq "HASH") {
      for my $k (sort keys %$node) { walk($node->{$k}, lc $k); }
    } elsif ($r eq "ARRAY") {
      walk($_, $key) for @$node;
    } elsif (defined $node && !$r) {
      my $v = "$node";
      my $vn = $norm_path->($v);
      # Secret path check across ALL MCP args
      if ($v =~ $secret || $vn =~ $secret) {
        push @findings, "secret\tMCP argument \"$key\" references a secret file path";
        return;
      }
      # Protected guardrail path check for write-allowlisted mutating MCP tools
      if ($is_mut && ($v =~ $guard_path || $vn =~ $guard_path)) {
        push @findings, "guardrail\tmutating MCP argument \"$key\" targets a protected guardrail path";
        return;
      }
      # DSN check across ALL MCP args (all comma-separated authority hosts + ?host= / ?hostaddr= libpq overrides + remote_env)
      return if $check_dsn_str->($v, "DB target");
      # Host / libpq conninfo params on DB tools (or any host=/hostaddr= conninfo in connection args)
      if ($is_db_tool && $key =~ /^(?:host|hostname|server|endpoint|dsn|uri|url|connection|connection_string|database_url|db_url|target|conninfo)$/) {
        if ($v =~ $remote_env || ($key =~ /^(?:host|hostname|server|endpoint)$/ && $v ne "" && $v !~ $local_host)) {
          push @findings, "db_target\tnon-localhost or staging/production DB target ($v) is blocked in MCP";
          return;
        }
        while ($v =~ /\b(?:host|hostaddr)\s*=\s*(?:\x27([^\x27]*)\x27|"([^"]*)"|([^\s&;]+))/gi) {
          my $ch = $1 // $2 // $3 // "";
          for my $part (split /,/, $ch) {
            $part =~ s/^\s+|\s+$//g;
            next if $part eq "";
            if ($part !~ $local_host || $part =~ $remote_env) {
              push @findings, "db_target\tnon-localhost or staging/production DB conninfo host ($part) is blocked in MCP";
              return;
            }
          }
        }
      }
      # DDL/DML/transaction/admin SQL check on DB tools or SQL-named arguments (skip non-SQL metadata keys like table/schema/host)
      my $is_sql_arg = ($key =~ /^(?:sql|query|statement|command|script)$/)
        || ($is_db_tool && $key !~ /^(?:host|hostname|server|endpoint|port|database|db|dbname|schema|table|table_name|object_name|user|username|format|explain|limit)$/);
      if ($is_sql_arg) {
        if ($v =~ $admin_fn) {
          my $fn = $1;
          push @findings, "sql_write\tadmin/IO SQL function ($fn) is not allowed through MCP (read-only queries only)";
          return;
        }
        if ($v =~ $ddl_dml) {
          my $kw = uc($1 // "FOR UPDATE/SHARE");
          push @findings, "sql_write\tDDL/DML/session SQL keyword ($kw) is not allowed through MCP (read-only queries only)";
          return;
        }
      }
    }
  }
  walk($in, "") if defined $in && !@findings;
  print "$findings[0]\n" if @findings;
')"

if [ -n "$verdict" ]; then
  kind="${verdict%%	*}"
  msg="${verdict#*	}"
  case "$kind" in
    secret)    deny "$msg (tool '$tool')" "never pass .env, keys, or credential paths to MCP tools" ;;
    guardrail) deny "$msg (tool '$tool')" "guardrail files are read-only for the agent; describe the change for a human" ;;
    sql_write) deny "$msg (tool '$tool')" "use read-only SELECT / EXPLAIN queries or migrations via git" ;;
    db_target) deny "$msg (tool '$tool')" "point DB MCP tools at local dev (localhost / 127.0.0.1) only" ;;
    *)         deny "$msg (tool '$tool')" ;;
  esac
fi

exit 0
