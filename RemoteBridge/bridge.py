#!/usr/bin/env python3
"""Local-only authenticated Agent Suite remote viewer and message queue."""
import argparse
import contextlib
import datetime as dt
import hashlib
import heapq
import hmac
import json
import math
import os
import re
import secrets
import sqlite3
import stat
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer

MAX_BODY = 16384
MAX_FILE = 262144
MAX_OUTPUT = 2 * 1024 * 1024
MAX_ENTRIES = 500
MESSAGE_WINDOW = 100
MAX_TARGET_FILES = 100
MAX_REMOTE_WRITES = 2000
PAIR_TTL = 120
TOKEN_TTL = 90 * 86400
ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,119}\Z")
TOKEN = re.compile(r"[A-Za-z0-9_-]{43}\Z")
CODE = re.compile(r"[0-9]{8}\Z")
HOST = re.compile(r"[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?\.ts\.net(?::443)?\Z")
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
FILE_FLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK

class APIError(Exception):
    def __init__(self, status, code):
        self.status, self.code = status, code

def iso(timestamp=None):
    return dt.datetime.fromtimestamp(time.time() if timestamp is None else timestamp, dt.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")

def date_key(value):
    if not isinstance(value, str) or len(value) > 40:
        raise ValueError()
    d = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if d.tzinfo is None:
        raise ValueError()
    return d.timestamp()

def good_id(value):
    return isinstance(value, str) and ID.fullmatch(value) is not None

def good_uuid(value):
    try:
        return isinstance(value, str) and str(uuid.UUID(value)) == value.lower()
    except ValueError:
        return False

def digest(value):
    return hashlib.sha256(value.encode("ascii")).hexdigest()

def unique_dict(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError()
        out[key] = value
    return out

def reject_constant(_):
    raise ValueError()

def parse_json(raw):
    return json.loads(raw.decode("utf-8"), object_pairs_hook=unique_dict, parse_constant=reject_constant)

def json_bytes(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode("utf-8")

@contextlib.contextmanager
def directory(root, parts=(), create=False):
    """No symlink following, including across ancestor changes, using dir-relative opens."""
    absolute = os.path.abspath(root)
    if os.path.realpath(absolute) != absolute:
        raise ValueError("unsafe directory")
    fd = os.open("/", DIR_FLAGS)
    try:
        for part in absolute.split("/")[1:] + list(parts):
            if not part or part in (".", "..") or "/" in part:
                raise ValueError("unsafe component")
            if create:
                try:
                    os.mkdir(part, mode=0o700, dir_fd=fd)
                except FileExistsError:
                    pass
            child = os.open(part, DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)

def get_record(fd, name):
    if not good_id(name.removesuffix(".json")) or not name.endswith(".json"):
        return None
    try:
        f = os.open(name, FILE_FLAGS, dir_fd=fd)
        with os.fdopen(f, "rb") as stream:
            st = os.fstat(stream.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_size >= MAX_FILE or st.st_nlink != 1:
                return None
            raw = stream.read(MAX_FILE)
            if len(raw) >= MAX_FILE:
                return None
        result = parse_json(raw)
        return result if isinstance(result, dict) else None
    except (OSError, ValueError, UnicodeError, RecursionError):
        return None

def safe_text(v, maximum=8000):
    return isinstance(v, str) and len(v.encode("utf-8")) <= maximum

def field_record(record, required, optional=()):
    if not isinstance(record, dict):
        return None
    try:
        for key in required:
            if key not in record or not safe_text(record[key]):
                return None
        for key in optional:
            if record.get(key) is not None and not safe_text(record[key]):
                return None
        result = {key: record[key] for key in required}
        result.update({key: record.get(key) for key in optional})
        return result
    except UnicodeError:
        return None

class Store:
    def __init__(self, root):
        self.root = os.path.abspath(root)
        with directory(self.root):
            pass

    def records(self, parts, validator, cap=MAX_ENTRIES, window_key=None, ids=None):
        try:
            with directory(self.root, parts) as fd:
                if window_key is not None:
                    # Keep only a bounded most-recent window; old local transcripts
                    # do not cause the remote reader to become permanently unusable.
                    with os.scandir(fd) as entries:
                        rows = (validator(get_record(fd, e.name),e.name[:-5])
                                for e in entries if e.name.endswith(".json") and good_id(e.name[:-5]))
                        return heapq.nlargest(cap,(r for r in rows if r is not None),key=window_key)
                names = [i+".json" for i in sorted(ids)] if ids is not None else sorted(x for x in os.listdir(fd) if x.endswith(".json") and good_id(x[:-5]))
                if len(names) > cap:
                    raise APIError(413, "too_many_records")
                out, total = [], 0
                for n in names:
                    r = validator(get_record(fd, n), n[:-5])
                    if r is not None:
                        total += len(json_bytes(r))
                        if total > MAX_OUTPUT:
                            raise APIError(413, "response_too_large")
                        out.append(r)
                return out
        except (FileNotFoundError, NotADirectoryError):
            return []

    def project(self, pid):
        if not good_id(pid):
            return None
        try:
            with directory(self.root, (pid,)) as fd:
                p = field_record(get_record(fd, "project.json"), ("id","name","updatedAt"), ("coordinatorID",))
                if p and p["id"] == pid and (p["coordinatorID"] is None or good_id(p["coordinatorID"])):
                    date_key(p["updatedAt"])
                    return p
        except (OSError, ValueError):
            pass
        return None

    def projects(self):
        with directory(self.root) as fd:
            ids = sorted(n for n in os.listdir(fd) if good_id(n))
        if len(ids) > MAX_ENTRIES:
            raise APIError(413, "too_many_projects")
        return sorted([p for pid in ids if (p := self.project(pid))], key=lambda x: date_key(x["updatedAt"]), reverse=True)

    def agents(self, pid):
        def validate(r, aid):
            a = field_record(r, ("id","projectID","displayName","model","role","status","task","detail","updatedAt"),
                             ("provider","parentAgentID","kind","specialty","profileID"))
            if not a or a["id"] != aid or a["projectID"] != pid:
                return None
            try:
                date_key(a["updatedAt"])
            except (ValueError, OverflowError):
                return None
            for key in ("parentAgentID","profileID"):
                if a[key] is not None and not good_id(a[key]):
                    return None
            for key in ("progress", "autoRoute"):
                v = r.get(key)
                if v is None or (key == "progress" and type(v) in (float,int) and math.isfinite(v)) or (key == "autoRoute" and type(v) is bool):
                    a[key] = v
                else:
                    return None
            return a
        return sorted(self.records((pid,"agents"), validate), key=lambda x: date_key(x["updatedAt"]), reverse=True)

    def profiles(self, pid):
        def validate(r, profile_id):
            p = field_record(r, ("id","projectID","displayName","specialty","kind","role","summary","source","status"),
                             ("reviewVersion","reviewedAt","model"))
            if not p or p["id"] != profile_id or p["projectID"] != pid or p["status"] != "historical":
                return None
            score = r.get("score")
            if score is not None and (type(score) not in (int,float) or not math.isfinite(score)):
                return None
            p["score"] = score
            return p
        return sorted(self.records((pid,"profiles"), validate), key=lambda x: x["displayName"].casefold())

    def snapshot(self):
        out, total = [], 0
        for p in self.projects():
            record = dict(p, agents=self.agents(p["id"]), profiles=self.profiles(p["id"]))
            total += len(json_bytes(record))
            if total > MAX_OUTPUT:
                raise APIError(413,"response_too_large")
            out.append(record)
        return {"projects":out}

    def messages(self, pid, aid, profile=False):
        channel, target = ("profile-messages","profileID") if profile else ("messages","agentID")
        def validate(r, mid):
            m = field_record(r, ("id","projectID",target,"author","body","createdAt"), ("coordinatorID","replyTo"))
            if not m or m["id"] != mid or not good_uuid(mid) or m["projectID"] != pid or m[target] != aid:
                return None
            if m["author"] not in (("user",) if profile else ("user","agent")):
                return None
            if m["coordinatorID"] is not None and not good_id(m["coordinatorID"]):
                return None
            if m["replyTo"] is not None and not good_uuid(m["replyTo"]):
                return None
            try:
                date_key(m["createdAt"])
            except (ValueError, OverflowError):
                return None
            return m
        key = lambda x:(date_key(x["createdAt"]),x["id"])
        return sorted(self.records((pid,channel,aid),validate,cap=MESSAGE_WINDOW,window_key=key),key=key)

    def markers(self,pid,aid,kind,ids):
        target = "profileID" if kind == "profile-transfers" else "agentID"
        fields = ("agentID","transferredAt") if kind == "profile-transfers" else (("replyID","relayedAt") if kind == "relay" else ("forwardedAt",))
        def validate(r,mid):
            m = field_record(r, ("id","projectID",target,"coordinatorID",*fields))
            if not m or m["id"] != mid or not good_uuid(mid) or m["projectID"] != pid or m[target] != aid or not good_id(m["coordinatorID"]):
                return None
            if kind == "profile-transfers" and not good_id(m["agentID"]):
                return None
            if kind == "relay" and not good_uuid(m["replyID"]):
                return None
            try:
                date_key(m[fields[-1]])
            except (ValueError, OverflowError):
                return None
            return m
        return {r["id"]:r for r in self.records((pid,kind,aid),validate,ids=ids)}

    @staticmethod
    def public_message(m, status):
        return {k: m.get(k) for k in ("id","author","body","createdAt","replyTo")} | {"status":status}

    def agent_messages(self,pid,aid):
        all_messages = self.messages(pid,aid)
        users = {m["id"]:m for m in all_messages if m["author"] == "user"}
        deliveries = self.markers(pid,aid,"delivery",users)
        relays = self.markers(pid,aid,"relay",users)
        delivered = {i for i,m in users.items() if m["coordinatorID"] is not None and deliveries.get(i,{}).get("coordinatorID") == m["coordinatorID"]}
        replies = [m for m in all_messages if m["author"] == "agent" and m["replyTo"] in delivered]
        visible = {m["id"]:m for m in replies if relays.get(m["replyTo"],{}).get("coordinatorID") == users[m["replyTo"]]["coordinatorID"] and relays[m["replyTo"]].get("replyID") == m["id"]}
        answered = {m["replyTo"] for m in visible.values()}
        pending = {m["replyTo"] for m in replies}
        return [self.public_message(m, "answered" if m["author"] == "agent" or m["id"] in answered else "awaitingRelay" if m["id"] in pending else "delivered" if m["id"] in delivered else "queued") for m in all_messages if m["author"] == "user" or m["id"] in visible]

    def profile_messages(self,pid,aid):
        questions = self.messages(pid,aid,True)
        transfers = self.markers(pid,aid,"profile-transfers",{q["id"] for q in questions})
        out, total = [], 0
        for q in questions:
            t = transfers.get(q["id"])
            status, reply = "queued", None
            if t:
                target = t["agentID"]
                # Load only the single referenced session, not arbitrary paths.
                actual = self.messages(pid,target)
                if any(m["id"] == q["id"] and m["author"] == "user" and m["coordinatorID"] == t["coordinatorID"] and m["body"] == q["body"] for m in actual):
                    status = "transferred"
                    reply = next((m for m in self.agent_messages(pid,t["agentID"]) if m["author"] == "agent" and m["replyTo"] == q["id"]),None)
            item = self.public_message(q,"answered" if reply else status)
            total += len(json_bytes(item)) + (len(json_bytes(reply)) if reply else 0)
            if total > MAX_OUTPUT:
                raise APIError(413,"response_too_large")
            out.append(item)
            if reply:
                out.append(reply)
        return out

    def global_coordinator(self):
        try:
            with directory(self.root,(".coordinator",)) as fd:
                c = field_record(get_record(fd,"coordinator.json"),
                    ("id","displayName","provider","model","status","updatedAt"),("task","detail"))
                if not c or not good_id(c["id"]):
                    return None
                date_key(c["updatedAt"])
                return c
        except (OSError,ValueError,OverflowError):
            return None

    def global_messages(self):
        def question(r,mid):
            q = field_record(r,("id","author","body","createdAt"),("replyTo",))
            if not q or not good_uuid(mid) or q["id"] != mid or q["author"] != "user" or q["replyTo"] is not None:
                return None
            try:
                date_key(q["createdAt"])
                return q
            except (ValueError,OverflowError):
                return None
        def claim(r,mid):
            c = field_record(r,("id","coordinatorID","claimedAt"))
            if not c or c["id"] != mid or not good_uuid(mid) or not good_id(c["coordinatorID"]):
                return None
            try:
                date_key(c["claimedAt"])
                return c
            except (ValueError,OverflowError):
                return None
        def reply(r,mid):
            a = field_record(r,("id","requestID","coordinatorID","author","body","createdAt","replyTo"))
            if not a or a["requestID"] != mid or a["replyTo"] != mid or not good_uuid(a["id"]) or not good_id(a["coordinatorID"]) or a["author"] != "agent":
                return None
            try:
                date_key(a["createdAt"])
                return a
            except (ValueError,OverflowError):
                return None
        key = lambda q:(date_key(q["createdAt"]),q["id"])
        questions = sorted(self.records((".coordinator","messages"),question,cap=MESSAGE_WINDOW,window_key=key),key=key)
        ids = {q["id"] for q in questions}
        claims = {c["id"]:c for c in self.records((".coordinator","claims"),claim,ids=ids)}
        replies = {a["requestID"]:a for a in self.records((".coordinator","replies"),reply,ids=ids)}
        out, used, total = [], set(ids), 0
        for q in questions:
            c,a = claims.get(q["id"]),replies.get(q["id"])
            if c and date_key(c["claimedAt"]) < date_key(q["createdAt"]):
                c = None
            if not c or not a or a["coordinatorID"] != c["coordinatorID"] or a["id"] in used or date_key(a["createdAt"]) < date_key(c["claimedAt"]):
                a = None
            item = self.public_message(q,"answered" if a else "delivered" if c else "queued")
            total += len(json_bytes(item))
            out.append(item)
            if a:
                item = self.public_message(a,"answered")
                total += len(json_bytes(item))
                out.append(item)
                used.add(a["id"])
            if total > MAX_OUTPUT:
                raise APIError(413,"response_too_large")
        return {"coordinator":self.global_coordinator(),"messages":out}

    def send_global(self,body):
        if not isinstance(body,str) or not body.strip() or not safe_text(body.strip()):
            raise APIError(400,"invalid_body")
        m = {"id":str(uuid.uuid4()),"author":"user","body":body.strip(),"createdAt":iso(),"replyTo":None}
        self.write_queued((".coordinator","messages"),m)
        return self.public_message(m,"queued")

    def ensure_target(self,pid,aid,profile):
        p = self.project(pid)
        if not p or not any(a["id"] == aid for a in (self.profiles(pid) if profile else self.agents(pid))):
            raise APIError(404,"not_found")
        return p

    def send(self,pid,aid,profile,body):
        p = self.ensure_target(pid,aid,profile)
        if not isinstance(body,str) or not body.strip() or not safe_text(body.strip()):
            raise APIError(400,"invalid_body")
        if not profile and not any(a["id"] == p["coordinatorID"] for a in self.agents(pid)):
            raise APIError(409,"coordinator_required")
        m = {"id":str(uuid.uuid4()),"projectID":pid,("profileID" if profile else "agentID"):aid,
             "author":"user","body":body.strip(),"createdAt":iso(),"coordinatorID":p["coordinatorID"]}
        if not profile:
            m["replyTo"] = None
        location = (pid,"profile-messages" if profile else "messages",aid)
        self.write_queued(location,m)
        return self.public_message(m,"queued")

    def write_queued(self,location,m):
        with directory(self.root,location,create=True) as fd:
            # Bound physical occupancy before creating a new immutable record.
            # Remote calls are serialized by Auth.queue_message.
            with os.scandir(fd) as entries:
                count = 0
                for e in entries:
                    if e.name.endswith(".json") and good_id(e.name[:-5]):
                        count += 1
                        if count >= MAX_TARGET_FILES:
                            raise APIError(429,"queue_full")
            name,temp = m["id"]+".json",".tmp-"+str(uuid.uuid4())
            f = os.open(temp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600,dir_fd=fd)
            try:
                with os.fdopen(f,"wb") as stream:
                    stream.write(json_bytes(m))
                    stream.flush()
                    os.fsync(stream.fileno())
                os.link(temp,name,src_dir_fd=fd,dst_dir_fd=fd,follow_symlinks=False)
            finally:
                os.unlink(temp,dir_fd=fd)

class Auth:
    def __init__(self,state):
        self.state = os.path.abspath(state)
        with directory(self.state,create=True) as fd:
            st = os.fstat(fd)
            if st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o700:
                raise ValueError("state directory must be private")
            f = os.open("auth.sqlite3",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW|os.O_NONBLOCK,0o600,dir_fd=fd)
            try:
                st = os.fstat(f)
                if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or stat.S_IMODE(st.st_mode) != 0o600 or st.st_nlink != 1:
                    raise ValueError("unsafe state database")
            finally:
                os.close(f)
            self.db_path = os.path.join(self.state,"auth.sqlite3")
        with self.transaction() as db:
            db.execute("CREATE TABLE IF NOT EXISTS pairing (id INTEGER PRIMARY KEY CHECK(id=1), digest TEXT, expires REAL, attempts INTEGER)")
            db.execute("CREATE TABLE IF NOT EXISTS devices (id TEXT PRIMARY KEY, name TEXT, digest TEXT UNIQUE, created REAL, expires REAL, revoked INTEGER NOT NULL DEFAULT 0)")
            db.execute("CREATE TABLE IF NOT EXISTS attempts (at REAL)")
            db.execute("CREATE TABLE IF NOT EXISTS write_quota (id INTEGER PRIMARY KEY CHECK(id=1), count INTEGER NOT NULL)")
            db.execute("INSERT OR IGNORE INTO write_quota VALUES (1,0)")

    @contextlib.contextmanager
    def transaction(self):
        with directory(self.state) as fd:
            for name in ("auth.sqlite3","auth.sqlite3-journal","auth.sqlite3-wal","auth.sqlite3-shm"):
                try:
                    st = os.stat(name,dir_fd=fd,follow_symlinks=False)
                    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_nlink != 1 or stat.S_IMODE(st.st_mode) & 0o077:
                        raise ValueError("unsafe database state")
                except FileNotFoundError:
                    if name == "auth.sqlite3":
                        raise
            db = sqlite3.connect(self.db_path,timeout=5,isolation_level=None)
            try:
                db.execute("PRAGMA journal_mode=DELETE")
                db.execute("BEGIN IMMEDIATE")
                yield db
                db.commit()
            except BaseException:
                db.rollback()
                raise
            finally:
                db.close()

    def queue_global(self,store,body):
        if not isinstance(body,str) or not body.strip() or not safe_text(body.strip()):
            raise APIError(400,"invalid_body")
        return self.reserve_and_write(lambda:store.send_global(body))

    def queue_message(self,store,pid,aid,profile,body):
        # Serialize all remote writes, including across bridge processes that
        # share the same state. Conservatively reserve the quota before the
        # filesystem write. A failed/interrupted write consumes its slot.
        # The second transaction serializes physical per-target occupancy.
        store.ensure_target(pid,aid,profile)
        if not isinstance(body,str) or not body.strip() or not safe_text(body.strip()):
            raise APIError(400,"invalid_body")
        return self.reserve_and_write(lambda:store.send(pid,aid,profile,body))

    def reserve_and_write(self,writer):
        with self.transaction() as db:
            if db.execute("SELECT count FROM write_quota WHERE id=1").fetchone()[0] >= MAX_REMOTE_WRITES:
                raise APIError(429,"queue_full")
            db.execute("UPDATE write_quota SET count=count+1 WHERE id=1")
        with self.transaction():
            return writer()

    def pair_code(self):
        code = f"{secrets.randbelow(100_000_000):08d}"
        expires = time.time()+PAIR_TTL
        with self.transaction() as db:
            db.execute("INSERT OR REPLACE INTO pairing VALUES (1,?,?,0)",(digest(code),expires))
        return {"code":code,"expiresAt":iso(expires)}

    def pair(self,code,name):
        if not isinstance(name,str) or not name.strip() or not safe_text(name.strip(),160) or any(ord(c)<32 for c in name):
            raise APIError(400,"invalid_device")
        now = time.time()
        result, error = None, None
        with self.transaction() as db:
            db.execute("DELETE FROM attempts WHERE at <= ?",(now-60,))
            if db.execute("SELECT COUNT(*) FROM attempts").fetchone()[0] >= 10:
                error = APIError(429,"rate_limited")
            else:
                db.execute("INSERT INTO attempts VALUES (?)",(now,))
                row = db.execute("SELECT digest,expires,attempts FROM pairing WHERE id=1").fetchone()
                if not row or row[1] <= now:
                    error = APIError(401,"invalid_code")
                elif row[2] >= 5:
                    error = APIError(429,"rate_limited")
                elif not isinstance(code,str) or not CODE.fullmatch(code) or not hmac.compare_digest(digest(code),row[0]):
                    db.execute("UPDATE pairing SET attempts=attempts+1 WHERE id=1")
                    error = APIError(401,"invalid_code")
                else:
                    db.execute("DELETE FROM pairing WHERE id=1")
                    token = secrets.token_urlsafe(32)
                    device_id = str(uuid.uuid4())
                    expiry = now+TOKEN_TTL
                    db.execute("INSERT INTO devices(id,name,digest,created,expires) VALUES (?,?,?,?,?)",(device_id,name.strip(),digest(token),now,expiry))
                    result = {"token":token,"deviceID":device_id,"expiresAt":iso(expiry)}
        if error:
            raise error
        return result

    def authenticate(self, header):
        if not isinstance(header,str) or not header.startswith("Bearer ") or not TOKEN.fullmatch(header[7:]):
            raise APIError(401,"unauthorized")
        with self.transaction() as db:
            row = db.execute("SELECT id FROM devices WHERE digest=? AND revoked=0 AND expires>?",(digest(header[7:]),time.time())).fetchone()
        if not row:
            raise APIError(401,"unauthorized")
        return row[0]

    def devices(self):
        with self.transaction() as db:
            return [{"deviceID":i,"deviceName":n,"createdAt":iso(c),"expiresAt":iso(e),"revoked":bool(r)} for i,n,c,e,r in db.execute("SELECT id,name,created,expires,revoked FROM devices ORDER BY created DESC")]

    def revoke(self,device_id):
        if not good_uuid(device_id):
            raise APIError(400,"invalid_device")
        with self.transaction() as db:
            cursor = db.execute("UPDATE devices SET revoked=1 WHERE id=?",(device_id,))
            return {"revoked":cursor.rowcount == 1}

class Bridge(HTTPServer):
    def __init__(self,store,auth,hosts,port):
        self.store,self.auth,self.hosts = store,auth,set(hosts)
        super().__init__(("127.0.0.1",port),Handler)
    def handle_error(self,request,client_address):
        pass
    def get_request(self):
        conn,address = super().get_request()
        conn.settimeout(5)
        return conn,address

class Handler(BaseHTTPRequestHandler):
    server_version = "AgentSuiteBridge"
    sys_version = ""
    protocol_version = "HTTP/1.0"
    def log_message(self,*args): pass
    def log_error(self,*args): pass
    def send_error(self,code,message=None,explain=None):
        self.respond(code,{"error":"invalid_request"})
    def respond(self,status,payload):
        raw = json_bytes(payload)
        if len(raw) > MAX_OUTPUT:
            status,raw = 413,b'{"error":"response_too_large"}'
        self.close_connection = True
        self.send_response(status)
        self.send_header("Content-Type","application/json; charset=utf-8")
        self.send_header("Content-Length",str(len(raw)))
        self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Connection","close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)
    def data(self,keys):
        lengths = self.headers.get_all("Content-Length") or []
        types = self.headers.get_all("Content-Type") or []
        if len(lengths) != 1 or not re.fullmatch(r"[0-9]{1,6}",lengths[0]) or len(types) != 1 or types[0].lower().split(";")[0].strip() != "application/json":
            raise APIError(400,"invalid_request")
        size = int(lengths[0])
        if size <= 0 or size > MAX_BODY:
            raise APIError(413,"request_too_large")
        raw = self.rfile.read(size)
        if len(raw) != size:
            raise APIError(400,"invalid_request")
        value = parse_json(raw)
        if not isinstance(value,dict) or set(value) != set(keys):
            raise APIError(400,"invalid_request")
        return value
    def handle_api(self,method):
        try:
            hosts = self.headers.get_all("Host") or []
            if len(hosts) != 1 or hosts[0].lower() not in self.server.hosts or self.headers.get_all("Origin") or self.headers.get_all("Transfer-Encoding"):
                raise APIError(400,"invalid_request")
            if len(self.requestline.split()) != 3 or self.requestline.split()[1] != self.path or not re.fullmatch(r"/[A-Za-z0-9._/-]{1,400}",self.path) or "//" in self.path or any(p in (".","..") for p in self.path.split("/")):
                raise APIError(400,"invalid_path")
            if method == "GET" and self.headers.get_all("Content-Length"):
                raise APIError(400,"invalid_request")
            if self.path == "/v1/health" and method == "GET":
                self.respond(200,{"ok":True})
                return
            auth = self.server.auth
            if self.path == "/v1/pair" and method == "POST":
                data = self.data(("code","deviceName"))
                self.respond(200,auth.pair(data["code"],data["deviceName"]))
                return
            headers = self.headers.get_all("Authorization") or []
            device = auth.authenticate(headers[0] if len(headers)==1 else None)
            if self.path == "/v1/logout" and method == "POST":
                if len(self.headers.get_all("Content-Length") or []) > 1:
                    raise APIError(400,"invalid_request")
                if self.headers.get("Content-Length","0") != "0":
                    self.data(())
                self.respond(200,auth.revoke(device))
                return
            store = self.server.store
            if self.path == "/v1/snapshot" and method == "GET":
                self.respond(200,store.snapshot())
                return
            if self.path == "/v1/coordinator/messages":
                if method == "POST":
                    body = self.data(("body",))["body"]
                    self.respond(202,{"message":auth.queue_global(store,body)})
                else:
                    self.respond(200,store.global_messages())
                return
            parts = self.path.split("/")
            if len(parts) != 7 or parts[1:3] != ["v1","projects"] or not good_id(parts[3]) or parts[4] not in ("agents","profiles") or not good_id(parts[5]) or parts[6] != "messages":
                raise APIError(404,"not_found")
            pid,aid,profile=parts[3],parts[5],parts[4]=="profiles"
            store.ensure_target(pid,aid,profile)
            if method == "POST":
                body = self.data(("body",))["body"]
                self.respond(202,{"message":auth.queue_message(store,pid,aid,profile,body)})
            else:
                self.respond(200,{"messages":store.profile_messages(pid,aid) if profile else store.agent_messages(pid,aid)})
        except APIError as error:
            self.respond(error.status,{"error":error.code})
        except (ValueError,UnicodeError,RecursionError):
            self.respond(400,{"error":"invalid_request"})
        except (OSError,sqlite3.Error,OverflowError):
            try:
                self.respond(503,{"error":"unavailable"})
            except OSError:
                pass
    def do_GET(self): self.handle_api("GET")
    def do_POST(self): self.handle_api("POST")
    def do_OPTIONS(self): self.respond(405,{"error":"method_not_allowed"})

def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root",required=True)
    parser.add_argument("--state-dir",required=True)
    sub = parser.add_subparsers(dest="action",required=True)
    serve = sub.add_parser("serve")
    serve.add_argument("--port",type=int,choices=[8765],default=8765)
    serve.add_argument("--host",action="append",default=[])
    sub.add_parser("pair-code")
    sub.add_parser("devices")
    sub.add_parser("global-read")
    sub.add_parser("global-send")
    sub.add_parser("revoke").add_argument("--device",required=True)
    args = parser.parse_args(argv)
    try:
        auth=Auth(args.state_dir)
        if args.action=="serve":
            if any(not HOST.fullmatch(h.lower()) for h in args.host):
                raise ValueError()
            hosts={"127.0.0.1","127.0.0.1:8765","localhost","localhost:8765"}
            for h in args.host:
                hostname = h.lower().removesuffix(":443")
                hosts.update((hostname,hostname+":443"))
            with Bridge(Store(args.root),auth,hosts,args.port) as bridge:
                bridge.serve_forever()
            return 0
        if args.action == "global-read":
            result = Store(args.root).global_messages()
        elif args.action == "global-send":
            raw = sys.stdin.buffer.read(MAX_BODY+1)
            if len(raw) > MAX_BODY:
                raise APIError(413,"request_too_large")
            value = parse_json(raw)
            if not isinstance(value,dict) or set(value) != {"body"}:
                raise APIError(400,"invalid_request")
            result = {"message":auth.queue_global(Store(args.root),value["body"])}
        else:
            result = auth.pair_code() if args.action=="pair-code" else auth.devices() if args.action=="devices" else auth.revoke(args.device)
        if len(json_bytes(result)) > MAX_OUTPUT:
            raise APIError(413,"response_too_large")
        print(json_bytes(result).decode("utf-8"))
        return 0
    except KeyboardInterrupt:
        return 0
    except APIError as error:
        print(json_bytes({"error":error.code}).decode("utf-8"),file=sys.stderr)
        return 1
    except (OSError,ValueError,sqlite3.Error,UnicodeError,RecursionError):
        print('{"error":"unavailable"}',file=sys.stderr)
        return 1

if __name__=="__main__":
    sys.exit(main())
