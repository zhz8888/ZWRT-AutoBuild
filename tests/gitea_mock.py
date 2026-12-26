#!/usr/bin/env python3
"""离线测试用的最小 Gitea REST API 桩。

只为发布/清理脚本实际调用的接口建模：Release、附件、标签与分支。
用法: gitea_mock.py <监听地址文件> <审计日志> [初始状态 JSON]
环境变量 MOCK_TOKEN 指定唯一接受的令牌，MOCK_FAIL_ASSET 指定注入失败的附件名。
"""
import json
import os
import pathlib
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT_FILE = pathlib.Path(sys.argv[1])
AUDIT = pathlib.Path(sys.argv[2])
TOKEN = os.environ.get("MOCK_TOKEN", "test-token")
FAIL_ASSET = os.environ.get("MOCK_FAIL_ASSET", "")
STATE = json.loads(pathlib.Path(sys.argv[3]).read_text(encoding="utf-8")) if len(sys.argv) > 3 else {}

REPOS = "/api/v1/repos/testowner/testrepo"
RELEASES = {int(r["id"]): r for r in STATE.get("releases", [])}
TAGS = set(STATE.get("tags", []))
BRANCHES = list(STATE.get("branches", ["main"]))
NEXT_RELEASE_ID = max(RELEASES, default=0) + 1
NEXT_ASSET_ID = 100


def audit(event):
    with AUDIT.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(event, ensure_ascii=False) + "\n")


class Handler(BaseHTTPRequestHandler):
    server_version = "GiteaMock/1"

    def log_message(self, fmt, *args):
        pass

    def reply(self, code, payload=None):
        body = b"" if payload is None else json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def authorized(self):
        if self.headers.get("Authorization") != "token " + TOKEN:
            self.reply(401, {"message": "token is required"})
            return False
        return True

    def read_body(self):
        return self.rfile.read(int(self.headers.get("Content-Length", "0")))

    def release_json(self, rel):
        tag = rel["tag_name"]
        html = "http://gitea.test/testowner/testrepo/releases/tag/" + urllib.parse.quote(tag, safe="")
        return {**rel, "id": rel["id"], "html_url": html, "assets": rel.get("assets", [])}

    # GET 只读查询
    def do_GET(self):
        if not self.authorized():
            return
        parsed = urllib.parse.urlsplit(self.path)
        raw_path = parsed.path
        query = urllib.parse.parse_qs(parsed.query)
        if raw_path.startswith(REPOS + "/releases/tags/"):
            enc_tag = raw_path[len(REPOS + "/releases/tags/"):]
            tag = urllib.parse.unquote(enc_tag)
            for rel in RELEASES.values():
                if rel["tag_name"] == tag:
                    audit({"method": "GET", "path": "release-by-tag", "tag": tag})
                    return self.reply(200, self.release_json(rel))
            audit({"method": "GET", "path": "release-by-tag", "tag": tag, "status": 404})
            return self.reply(404, {"message": "not found"})
        if raw_path == REPOS + "/branches":
            page = int(query.get("page", ["1"])[0])
            limit = min(int(query.get("limit", ["30"])[0]), 50)
            start = (page - 1) * limit
            chunk = BRANCHES[start:start + limit]
            audit({"method": "GET", "path": "branches", "page": page, "limit": limit, "count": len(chunk)})
            return self.reply(200, [{"name": name} for name in chunk])
        self.reply(404, {"message": "unknown mock GET " + raw_path})

    # DELETE 删除 Release、标签与分支
    def do_DELETE(self):
        if not self.authorized():
            return
        raw_path = urllib.parse.urlsplit(self.path).path
        if raw_path.startswith(REPOS + "/releases/"):
            try:
                rel_id = int(raw_path[len(REPOS + "/releases/"):])
            except ValueError:
                return self.reply(400, {"message": "bad release id"})
            rel = RELEASES.pop(rel_id, None)
            audit({"method": "DELETE", "path": "release", "id": rel_id, "existed": rel is not None})
            return self.reply(204 if rel else 404)
        if raw_path.startswith(REPOS + "/tags/"):
            tag = urllib.parse.unquote(raw_path[len(REPOS + "/tags/"):])
            existed = tag in TAGS
            TAGS.discard(tag)
            audit({"method": "DELETE", "path": "tag", "tag": tag, "existed": existed})
            return self.reply(204 if existed else 404)
        if raw_path.startswith(REPOS + "/branches/"):
            name = urllib.parse.unquote(raw_path[len(REPOS + "/branches/"):])
            existed = name in BRANCHES
            if existed:
                BRANCHES.remove(name)
            audit({"method": "DELETE", "path": "branch", "name": name, "existed": existed})
            return self.reply(204 if existed else 404)
        self.reply(404, {"message": "unknown mock DELETE " + raw_path})

    # POST 创建草稿 Release 与上传附件
    def do_POST(self):
        if not self.authorized():
            return
        parsed = urllib.parse.urlsplit(self.path)
        raw_path = parsed.path
        query = urllib.parse.parse_qs(parsed.query)
        if raw_path == REPOS + "/releases":
            global NEXT_RELEASE_ID
            body = json.loads(self.read_body().decode("utf-8"))
            rel = {
                "id": NEXT_RELEASE_ID,
                "tag_name": body["tag_name"],
                "name": body.get("name", ""),
                "body": body.get("body", ""),
                "draft": bool(body.get("draft", False)),
                "prerelease": bool(body.get("prerelease", False)),
                "assets": [],
            }
            RELEASES[NEXT_RELEASE_ID] = rel
            NEXT_RELEASE_ID += 1
            audit({"method": "POST", "path": "create-release", "id": rel["id"], "tag": rel["tag_name"], "draft": rel["draft"]})
            return self.reply(201, self.release_json(rel))
        if raw_path.startswith(REPOS + "/releases/") and raw_path.endswith("/assets"):
            global NEXT_ASSET_ID
            rel_id = int(raw_path[len(REPOS + "/releases/"):-len("/assets")])
            rel = RELEASES.get(rel_id)
            if rel is None:
                return self.reply(404, {"message": "release not found"})
            name = urllib.parse.unquote(query.get("name", [""])[0])
            body = self.read_body()
            if not name or name == FAIL_ASSET or b"filename=" not in body[:4096]:
                audit({"method": "POST", "path": "asset", "release_id": rel_id, "name": name, "ok": False})
                return self.reply(500, {"message": "injected attachment failure"})
            asset = {"id": NEXT_ASSET_ID, "name": name, "size": len(body)}
            NEXT_ASSET_ID += 1
            rel["assets"].append(asset)
            audit({"method": "POST", "path": "asset", "release_id": rel_id, "name": name, "ok": True, "multipart": True})
            return self.reply(201, asset)
        self.reply(404, {"message": "unknown mock POST " + raw_path})

    # PATCH 发布草稿
    def do_PATCH(self):
        if not self.authorized():
            return
        raw_path = urllib.parse.urlsplit(self.path).path
        if raw_path.startswith(REPOS + "/releases/"):
            rel_id = int(raw_path[len(REPOS + "/releases/"):])
            rel = RELEASES.get(rel_id)
            if rel is None:
                return self.reply(404, {"message": "release not found"})
            body = json.loads(self.read_body().decode("utf-8"))
            rel.update(body)
            if not rel["draft"]:
                TAGS.add(rel["tag_name"])
            audit({"method": "PATCH", "path": "release", "id": rel_id, "draft": rel["draft"]})
            return self.reply(200, self.release_json(rel))
        self.reply(404, {"message": "unknown mock PATCH " + raw_path})


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
PORT_FILE.write_text(str(server.server_port), encoding="ascii")
server.serve_forever()
