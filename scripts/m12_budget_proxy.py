#!/usr/bin/env python3
"""Single-campaign fail-closed OpenAI relay; standard library only.

This is a conservative admission envelope, NOT the provider invoice. Never
release a reservation, including HTTP errors, timeouts or unknown outcomes.
Only the parent process possesses the actual OpenAI key.
"""
import contextlib
import hashlib
import http.server
import json
import os
import secrets
import threading
import time
import urllib.error
import urllib.request
from decimal import Decimal, ROUND_FLOOR

MODEL = "gpt-4o-mini-2024-07-18"
# Deliberately conservative ceilings, to be verified by the operator before
# use. Context limit from the model documentation; no cached-token discount.
CONTEXT = 128000
MAX_OUTPUT = 8192
INPUT_MICRO_PER_TOKEN = Decimal("0.25")
OUTPUT_MICRO_PER_TOKEN = Decimal("1.00")
RESERVE = int(CONTEXT * INPUT_MICRO_PER_TOKEN + MAX_OUTPUT * OUTPUT_MICRO_PER_TOKEN)
ALLOWED_KEYS = {"model", "messages", "tools", "tool_choice", "parallel_tool_calls",
                "max_tokens", "max_completion_tokens", "temperature", "top_p",
                "stream", "n", "stop", "response_format", "frequency_penalty",
                "presence_penalty", "seed", "service_tier", "logprobs",
                "top_logprobs", "user"}


def limits(euros, eur_per_usd):
    e, fx = Decimal(str(euros)), Decimal(str(eur_per_usd))
    if not e.is_finite() or not fx.is_finite() or not Decimal("5") <= e <= Decimal("10") or fx <= 0:
        raise ValueError("budget 5..10 EUR and positive all-in EUR/USD required")
    total = int((e / fx * 1_000_000).to_integral_value(rounding=ROUND_FLOOR))
    return {"total": total, "prequal": total // 5, "main": total * 7 // 10,
            "unallocated": total - total // 5 - total * 7 // 10}


def validate_request(obj):
    if not isinstance(obj, dict) or set(obj) - ALLOWED_KEYS:
        raise ValueError("unsupported request fields")
    if obj.get("model") != MODEL or obj.get("n", 1) != 1 or obj.get("stream", False) is not False:
        raise ValueError("only pinned single nonstreaming text model")
    if obj.get("service_tier", "default") not in ("default", "auto"):
        raise ValueError("nonstandard tier refused")
    tok = [obj[k] for k in ("max_tokens", "max_completion_tokens") if k in obj]
    if len(tok) != 1 or type(tok[0]) is not int or not 1 <= tok[0] <= MAX_OUTPUT:
        raise ValueError("explicit bounded output required")
    messages = obj.get("messages")
    if not isinstance(messages, list) or not messages:
        raise ValueError("messages required")
    for m in messages:
        if not isinstance(m, dict) or m.get("role") not in ("system", "developer", "user", "assistant", "tool"):
            raise ValueError("unsupported message")
        if m.get("content") is not None and not isinstance(m["content"], str):
            raise ValueError("only text content allowed")
    for tool in obj.get("tools") or []:
        if tool.get("type") != "function":
            raise ValueError("paid hosted tools refused")
    # Standard tier explicitly selected; raw incoming/outgoing hashes retained.
    obj["service_tier"] = "default"
    return obj


class Budget:
    def __init__(self, path, caps):
        self.path, self.caps = path, caps
        self.lock = threading.Lock()
        self.spent = {"prequal": 0, "main": 0}
        self.phase, self.case, self.case_count, self.case_limit = "", "", 0, 0
        self.halted = False
        self.main_unlocked = False
        self.seq = 0
        # Never continue a previously spent campaign in another process.
        with path.open("x", encoding="utf-8"):
            pass
        self.log({"kind": "budget_open", "limits_microusd": caps,
                  "reserve_per_request": RESERVE})

    def log(self, row):
        with self.path.open("a", encoding="utf-8") as f:
            f.write(json.dumps({"ts": time.time(), **row}, ensure_ascii=True) + "\n")
            f.flush()
            os.fsync(f.fileno())

    def unlock_main(self, gate_hash):
        with self.lock:
            if self.halted or self.main_unlocked or len(gate_hash) != 64:
                raise RuntimeError("main gate refused")
            self.log({"kind":"main_unlocked","prequalification_sha256":gate_hash})
            self.main_unlocked=True

    def begin_case(self, phase, case, max_calls):
        with self.lock:
            if self.halted or phase not in self.spent or (phase=="main" and not self.main_unlocked):
                raise RuntimeError("phase not admitted")
            self.phase, self.case = phase, case
            self.case_count, self.case_limit = 0, max_calls

    def reserve(self, incoming, outgoing):
        with self.lock:
            p = self.phase
            if (self.halted or p not in self.spent or self.case_count >= self.case_limit
                    or self.spent[p] + RESERVE > self.caps[p]
                    or sum(self.spent.values()) + RESERVE > self.caps["total"]):
                self.log({"kind": "refused", "phase": p, "case": self.case,
                          "reason": "budget_or_halt"})
                self.halted = True
                return None
            self.seq += 1
            self.case_count += 1
            self.spent[p] += RESERVE
            row = {"kind": "reserve_before_send", "id": self.seq, "phase": p,
                   "case": self.case, "reserved_microusd": RESERVE,
                   "incoming_sha256": hashlib.sha256(incoming).hexdigest(),
                   "upstream_sha256": hashlib.sha256(outgoing).hexdigest()}
            self.log(row)  # Durable before dispatch; no retry on failed log.
            return self.seq

    def complete(self, seq, response, status, request_id, usage, unknown):
        with self.lock:
            self.log({"kind": "upstream_result", "id": seq, "status": status,
                      "request_id": request_id, "response_sha256": hashlib.sha256(response).hexdigest(),
                      "usage": usage, "unknown": unknown})
            if unknown:
                self.halted = True


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


@contextlib.contextmanager
def relay(budget, key):
    token = secrets.token_urlsafe(32)
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass
        def reply(self, status, body):
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        def do_POST(self):
            if self.path not in ("/v1/chat/completions", "/chat/completions") or self.headers.get("Authorization") != "Bearer " + token:
                return self.reply(403, b'{"error":{"message":"relay authorization refused"}}')
            try:
                n = int(self.headers.get("Content-Length", "0"))
                if not 0 < n <= 2_000_000:
                    raise ValueError()
                raw = self.rfile.read(n)
                obj = validate_request(json.loads(raw))
                outgoing = json.dumps(obj, separators=(",", ":"), ensure_ascii=False).encode()
                seq = budget.reserve(raw, outgoing)
            except (ValueError, TypeError, OSError):
                return self.reply(400, b'{"error":{"message":"relay admission refused"}}')
            if seq is None:
                return self.reply(429, b'{"error":{"message":"campaign ceiling reached"}}')
            status, body, request_id, usage, unknown = 502, b'{"error":{"message":"upstream outcome unknown"}}', "", None, True
            try:
                req = urllib.request.Request("https://api.openai.com/v1/chat/completions",
                    data=outgoing, headers={"Authorization": "Bearer " + key,
                    "Content-Type": "application/json"}, method="POST")
                with opener.open(req, timeout=110) as resp:
                    status = resp.status
                    request_id = resp.headers.get("x-request-id", "")
                    body = resp.read(8_000_001)
                result = json.loads(body)
                u = result.get("usage", {})
                pt, ct = u.get("prompt_tokens"), u.get("completion_tokens")
                if (len(body) <= 8_000_000 and status == 200 and result.get("model") == MODEL
                        and type(pt) is int and type(ct) is int and 0 <= pt <= CONTEXT
                        and 0 <= ct <= MAX_OUTPUT and result.get("service_tier", "default") == "default"):
                    usage = {"prompt_tokens": pt, "completion_tokens": ct}
                    unknown = False
            except urllib.error.HTTPError as e:
                status, request_id = e.code, e.headers.get("x-request-id", "")
                body = e.read(8_000_001)
            except Exception:
                pass  # No exception text or API key in logs.
            # Never forward a real credential even if an upstream error echoes it.
            if key.encode() in body:
                body=body.replace(key.encode(),b"[REDACTED]")
                unknown=True
            budget.complete(seq, body, status, request_id, usage, unknown)
            self.reply(status, body)
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        yield "http://127.0.0.1:" + str(server.server_port) + "/v1", token
    finally:
        server.shutdown()
        server.server_close()
        worker.join(timeout=120)
