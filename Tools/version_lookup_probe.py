#!/usr/bin/env python3
"""Probe the local Appleseum version lookup.

The version picker calls POST /api/catalog/{appId}/versions. On a cold cache the
service resolves Apple metadata for every item in the requested page inside that
single request, so using limit=100 (the old allPages lookup) can take minutes and
hit the client timeout. This script measures the same request so you can see how
long it takes, how many items came back, and how many still have no version text.

Usage:
  python3 Tools/version_lookup_probe.py --app-id 1143402987 --limit 30
  python3 Tools/version_lookup_probe.py --app-id 1143402987 --limit 100
"""
import argparse
import json
import sys
import time
import urllib.error
import urllib.request


def request(base, method, path, body=None, csrf=None, timeout=330):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    if csrf:
        req.add_header("X-CSRF-Token", csrf)
    req.timeout = timeout
    try:
        with urllib.request.urlopen(req) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()


def find_service(port=None):
    ports = [port] if port else range(18080, 18121)
    for candidate in ports:
        base = f"http://127.0.0.1:{candidate}"
        try:
            status, body = request(base, "GET", "/api/health", timeout=1)
            if status == 200 and json.loads(body).get("ok"):
                return base
        except Exception:
            continue
    raise SystemExit("找不到本机运行中的 Appleseum 服务，请先启动启动器。")


def main():
    parser = argparse.ArgumentParser(description="测量版本号查询请求的耗时与返回内容")
    parser.add_argument("--app-id", type=int, default=1143402987, help="App Store 商品编号，默认是崩坏3")
    parser.add_argument("--limit", type=int, default=30, help="每页条数，默认 30")
    parser.add_argument("--port", type=int, default=None, help="服务端口，默认自动搜索 18080-18120")
    args = parser.parse_args()

    base = find_service(args.port)
    print(f"service: {base}")
    status, body = request(base, "GET", "/api/state")
    if status != 200:
        raise SystemExit(f"/api/state HTTP {status}: {body[:200]!r}")
    state = json.loads(body)
    if not state.get("csrf"):
        raise SystemExit("服务尚未登录，请先在启动器中登录 Apple 账号。")
    if not state.get("account"):
        raise SystemExit("当前服务没有已登录的 Apple 账号。")
    print(f"account logged in: yes; catalog: {state.get('catalog', {}).get('status')}")

    payload = {"move": "", "revision": "", "cursor": "", "limit": args.limit}
    print(f"POST /api/catalog/{args.app_id}/versions limit={args.limit} ...")
    started = time.monotonic()
    status, body = request(base, "POST", f"/api/catalog/{args.app_id}/versions",
                           payload, state["csrf"], timeout=330)
    elapsed = time.monotonic() - started
    if status != 200:
        try:
            code = json.loads(body).get("code") or json.loads(body)
        except Exception:
            code = body[:200]
        print(f"FAILED HTTP {status} after {elapsed:.2f}s: {code}")
        sys.exit(1)

    page = json.loads(body)
    items = page.get("items") or []
    empty = [item for item in items if not item.get("version")]
    failed = [item for item in items if item.get("error")]
    print(f"OK in {elapsed:.2f}s: total={page.get('total')} returned={len(items)} "
          f"next={page.get('next')}")
    print(f"empty_version={len(empty)} item_errors={len(failed)}")
    if items:
        first, last = items[0], items[-1]
        print(f"first={first.get('version')!r} latest={first.get('latest')} "
              f"last={last.get('version')!r}")
    if empty:
        print("部分条目仍缺少版本号：服务在本次请求内尚未解析完这些版本的 Apple 元数据，"
              "旧客户端可能已超时或被取消。")


if __name__ == "__main__":
    main()
