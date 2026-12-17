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
  # Split camelCase into snake_case so writeFile / replaceSymbolBody match token boundaries cleanly
  $action =~ s/([a-z0-9])([A-Z])/$1_$2/g;
  my $lc = lc $action;
  if ($lc =~ /(?:^|[_.\-\/])(write|edit|replace|rename|delete|create_file|execute_shell|run_command|drop|insert|update)(?:[_.\-\/]|$)/) {
    print $1;
  }
')"
if [ -n "$mut_hit" ] && ! is_write_allowlisted; then
  deny "mutating/shell MCP tool '$tool' (matched '$mut_hit') is blocked — route code edits through native Edit/Write so guard-files and post-edit run" \
    "use native Edit/Write/Bash tools, or allowlist explicitly via KIT_MCP_ALLOW_WRITE"
fi

# 2) Inspect all MCP tool_input arguments (recursive JSON walk) for secret paths, DDL/DML SQL, and non-local DB targets
verdict="$(TOOL="$tool" perl -MJSON::PP -e '
  my $d = eval { JSON::PP->new->decode($ENV{HOOK_INPUT}) } or exit 0;
  my $in = $d->{tool_input};
  exit 0 unless defined $in;
  my $tool = lc($ENV{TOOL} // "");
  my $is_db_tool = ($tool =~ /(?:postgres|pg|mysql|mariadb|sqlite|mssql|oracle|mongo|redis|sql|db)/) ? 1 : 0;

  my $secret = qr{(?i)(^|[/\s"'\''=])\.env(\.(?!([^/\s"'\'']+\.)?(example|sample|template|dist)(?=$|[\s"'\'';|&)]))[^/\s"'\'']+)?(?=$|[\s"'\'';|&)])|\.(pem|key|p12|pfx|jks|keystore)\b|(^|[/\s"'\''])id_(rsa|ed25519|ecdsa|dsa)\b|(^|[/\s"'\''])\.aws/credentials\b|(^|[/\s"'\''])\.ssh(?:/|$)|(^|[/\s"'\''])credentials(\.json)?\b|service-account[^/\s"'\'']*\.json\b|(^|[/\s"'\''])secrets?(?:/|$)|\.tfstate(\.backup)?\b|(^|[/\s"'\''])\.(npmrc|pypirc|netrc)\b};
  my $ddl_dml = qr{\b(INSERT|UPDATE|DELETE|DROP|ALTER|TRUNCATE|GRANT|REVOKE|CREATE|COPY)\b}i;
  my $dsn_re  = qr{\b(postgres(?:ql)?|mysql|mariadb|mongodb(?:\+srv)?|redis|rediss|amqp|amqps|mssql|sqlserver)://(?:[^@\s/]+@)?(\[[^\]]+\]|[^:/\s\?]+)}i;
  my $local_host = qr{^(?:localhost|127\.0\.0\.1|0\.0\.0\.0|::1|\[::1\]|host\.docker\.internal)$}i;
  my $remote_env = qr{(?:staging|stage|prod|production|rds\.amazonaws\.com|supabase\.co|neon\.tech|cloudsql|database\.azure\.com|render\.com|fly\.dev)}i;

  my $norm_path = sub {
    my $s = shift;
    $s =~ s{\\}{/}g;
    1 while $s =~ s{/(?:\./)+}{/}g;
    1 while $s =~ s{[^/\s]+/\.\./}{}g;
    return $s;
  };

  my @findings;
  sub walk {
    my ($node, $key) = @_;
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
      # DSN check across ALL MCP args (any DB connection URI to non-localhost or staging/prod)
      while ($v =~ /$dsn_re/g) {
        my $host = $2;
        if ($host !~ $local_host || $v =~ $remote_env) {
          push @findings, "db_target\tnon-localhost or staging/production DB target ($host) is blocked in MCP";
          return;
        }
      }
      # Host / connection string params on DB tools
      if ($is_db_tool && $key =~ /^(?:host|hostname|server|endpoint|dsn|uri|url|connection|connection_string|database_url|db_url|target)$/) {
        if ($v =~ $remote_env || ($key =~ /^(?:host|hostname|server|endpoint)$/ && $v ne "" && $v !~ $local_host)) {
          push @findings, "db_target\tnon-localhost or staging/production DB target ($v) is blocked in MCP";
          return;
        }
      }
      # DDL/DML SQL check on DB tools or SQL-named arguments
      if (($is_db_tool || $key =~ /^(?:sql|query|statement|command|script)$/) && $v =~ $ddl_dml) {
        my $kw = uc($1);
        push @findings, "sql_write\tDDL/DML SQL keyword ($kw) is not allowed through MCP (read-only queries only)";
        return;
      }
    }
  }
  walk($in, "");
  print "$findings[0]\n" if @findings;
')"

if [ -n "$verdict" ]; then
  kind="${verdict%%	*}"
  msg="${verdict#*	}"
  case "$kind" in
    secret)    deny "$msg (tool '$tool')" "never pass .env, keys, or credential paths to MCP tools" ;;
    sql_write) deny "$msg (tool '$tool')" "use read-only SELECT / EXPLAIN queries or migrations via git" ;;
    db_target) deny "$msg (tool '$tool')" "point DB MCP tools at local dev (localhost / 127.0.0.1) only" ;;
    *)         deny "$msg (tool '$tool')" ;;
  esac
fi

exit 0
