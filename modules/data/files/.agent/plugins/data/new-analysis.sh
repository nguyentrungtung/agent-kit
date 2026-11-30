# kit-new analysis "<question>" → docs/data/analysis/<date>-<slug>.md + analysis/<slug>/ for its queries (module data)
title="$*"; [ -n "$title" ] || die 'usage: kit-new analysis "<business question>"'
s="$(slug "$title")"; s="${s:-analysis}"; mkdir -p "$KIT_ROOT/analysis/$s"
render "$TPL/analysis-report.md" "$KIT_ROOT/docs/data/analysis/$(today)-$s.md" TITLE="$title" DATE="$(today)" SLUG="$s"
info "queries go in analysis/$s/NN-<name>.sql — run each with .agent/scripts/kit-dq query <file>; cite it next to every number"
