#!/usr/bin/env python3
"""A tiny fake GitLab REST API (issues, labels, merge_requests, pipelines, ci/lint) for tests/regressions*.sh.
Logs every request as one JSON line.
usage: fake-gitlab.py <log-file> <port-file>   (token expected: secret-token; issue 7 is pre-seeded for `kit-task pull`)"""
import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG, PORTFILE, TOKEN = sys.argv[1], sys.argv[2], "secret-token"
issues = {
    7: {
        "iid": 7,
        "title": "Fix login",
        "description": "Users cannot log in",
        "labels": ["bug", "priority:P1"],
        "state": "opened",
    }
}
mrs = {}
pipelines = {}
nxt_issue = [41]
nxt_mr = [101]


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _do(self, method):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n).decode() if n else ""
        ctype = self.headers.get("Content-Type", "")
        if "application/json" in ctype and raw:
            try:
                form = json.loads(raw)
            except Exception:
                form = {"_raw": raw}
        else:
            form = {
                k: v[0]
                for k, v in urllib.parse.parse_qs(raw, keep_blank_values=True).items()
            }
        parsed = urllib.parse.urlparse(self.path)
        query = {
            k: v[0]
            for k, v in urllib.parse.parse_qs(parsed.query, keep_blank_values=True).items()
        }
        with open(LOG, "a") as f:
            f.write(
                json.dumps(
                    {
                        "m": method,
                        "p": self.path,
                        "token": self.headers.get("PRIVATE-TOKEN"),
                        "form": form,
                    }
                )
                + "\n"
            )

        def send(code, obj):
            b = json.dumps(obj).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(b)))
            self.end_headers()
            self.wfile.write(b)

        if self.headers.get("PRIVATE-TOKEN") != TOKEN:
            return send(401, {"message": "401 Unauthorized"})

        parts = parsed.path.split("/")  # '', api, v4, projects, <project>, <kind>, [id], [action]
        kind = parts[5] if len(parts) > 5 else ""

        if kind == "labels":
            return send(201, {"id": 1})

        if kind == "issues" and method == "POST":
            i = nxt_issue[0]
            nxt_issue[0] += 1
            issues[i] = {
                "iid": i,
                "title": form["title"],
                "description": form.get("description", ""),
                "labels": form.get("labels", "").split(","),
                "state": "opened",
            }
            return send(
                201,
                dict(
                    issues[i],
                    web_url="http://127.0.0.1:%d/acme/app/-/issues/%d"
                    % (self.server.server_port, i),
                ),
            )

        if kind == "issues" and len(parts) > 6:
            it = issues.get(int(parts[6]))
            if it is None:
                return send(404, {"message": "404 Not found"})
            if method == "PUT":
                ev = form.get("state_event")
                if ev:
                    it["state"] = "closed" if ev == "close" else "opened"
                for k in ("title", "description"):
                    if k in form:
                        it[k] = form[k]
            return send(200, it)

        if kind == "merge_requests":
            if method == "GET" and len(parts) == 6:
                st = query.get("state", "")
                src = query.get("source_branch", "")
                tgt = query.get("target_branch", "")
                out = [
                    m
                    for m in mrs.values()
                    if (not st or m["state"] == st)
                    and (not src or m["source_branch"] == src)
                    and (not tgt or m["target_branch"] == tgt)
                ]
                return send(200, out)
            if method == "POST" and len(parts) == 6:
                i = nxt_mr[0]
                nxt_mr[0] += 1
                mr = {
                    "iid": i,
                    "title": form.get("title", ""),
                    "description": form.get("description", ""),
                    "source_branch": form.get("source_branch", ""),
                    "target_branch": form.get("target_branch", ""),
                    "state": "opened",
                    "remove_source_branch": form.get("remove_source_branch", "false"),
                    "web_url": "http://127.0.0.1:%d/acme/app/-/merge_requests/%d"
                    % (self.server.server_port, i),
                }
                mrs[i] = mr
                return send(201, mr)
            if method == "PUT" and len(parts) > 7 and parts[7] == "merge":
                iid = int(parts[6])
                mr = mrs.get(iid)
                if mr is None:
                    return send(404, {"message": "404 Not found"})
                mr["state"] = "merged"
                mr["squash"] = form.get("squash", "false")
                return send(200, mr)

        if kind == "pipelines":
            if method == "GET" and len(parts) == 6:
                ref = query.get("ref", "")
                if ref == "fail-branch":
                    return send(200, [{"id": 502, "ref": ref, "status": "failed"}])
                return send(200, [{"id": 501, "ref": ref, "status": "success"}])
            if method == "GET" and len(parts) > 6:
                pid = int(parts[6])
                st = "failed" if pid == 502 else "success"
                return send(200, {"id": pid, "status": st})

        if kind == "ci" and len(parts) > 6 and parts[6] == "lint" and method == "POST":
            content = form.get("content", "") if isinstance(form, dict) else ""
            if "INVALID_YAML_MARKER" in content or ":\n  - [" in content:
                return send(200, {"valid": False, "errors": ["Invalid CI YAML syntax"]})
            return send(200, {"valid": True, "errors": []})

        send(404, {"message": "404 Not found"})

    def do_GET(self):
        self._do("GET")

    def do_POST(self):
        self._do("POST")

    def do_PUT(self):
        self._do("PUT")


srv = HTTPServer(("127.0.0.1", 0), H)
open(PORTFILE, "w").write(str(srv.server_port))
srv.serve_forever()
