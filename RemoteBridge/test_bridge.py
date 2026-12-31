#!/usr/bin/env python3
"""All tests use disposable synthetic stores and private loopback sockets."""
import concurrent.futures
import contextlib
import http.client
import json
import os
from pathlib import Path
import tempfile
import subprocess
import sys
import threading
import time
import unittest
from unittest.mock import patch
import uuid
from bridge import APIError, Auth, Bridge, Store, iso

class BridgeTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.base=Path(self.temp.name).resolve()
        self.root=self.base/"projects"
        self.root.mkdir()
        self.auth=Auth(self.base/"private")
        self.add("p/project.json",{"id":"p","name":"Fixture","coordinatorID":"c","updatedAt":iso()})
        for i in ("a","c"):
            self.add(f"p/agents/{i}.json",{"id":i,"projectID":"p","displayName":i,"model":"unknown","role":"worker" if i=="a" else "coordinator","status":"working","task":"test","detail":"fixture","updatedAt":iso(),"privateThought":"never display"})
        self.add("p/profiles/r.json",{"id":"r","projectID":"p","displayName":"Historical","specialty":"test","kind":"agent","role":"worker","summary":"prior review","source":"fixture","status":"historical"})
        self.store=Store(self.root)
    def tearDown(self):
        self.temp.cleanup()
    def add(self,path,value):
        dest=self.root/path
        dest.parent.mkdir(parents=True,exist_ok=True)
        dest.write_text(json.dumps(value))
    def fail(self,status,call,*args):
        with self.assertRaises(APIError) as e:
            call(*args)
        self.assertEqual(e.exception.status,status)
    def pair(self):
        return self.auth.pair(self.auth.pair_code()["code"],"Fixture phone")
    def test_leading_zero_and_token_storage(self):
        with patch("bridge.secrets.randbelow",return_value=42):
            code=self.auth.pair_code()
        self.assertEqual(code["code"],"00000042")
        result=self.auth.pair(code["code"],"Phone")
        self.assertEqual(len(result["token"]),43)
        self.assertEqual(self.auth.authenticate("Bearer "+result["token"]),result["deviceID"])
        self.assertNotIn(result["token"].encode(),(self.base/"private/auth.sqlite3").read_bytes())
        self.fail(401,self.auth.pair,code["code"],"replay")
        self.auth.revoke(result["deviceID"])
        self.fail(401,self.auth.authenticate,"Bearer "+result["token"])
    def test_expiry(self):
        code=self.auth.pair_code()["code"]
        with patch("bridge.time.time",return_value=time.time()+121):
            self.fail(401,self.auth.pair,code,"Phone")
    def test_guess_limit_global(self):
        code=self.auth.pair_code()["code"]
        wrong="00000000" if code!="00000000" else "99999999"
        for _ in range(5): self.fail(401,self.auth.pair,wrong,"Phone")
        self.fail(429,self.auth.pair,code,"Phone")
        code=self.auth.pair_code()["code"]
        wrong="00000000" if code!="00000000" else "99999999"
        for _ in range(4): self.fail(401,self.auth.pair,wrong,"Phone")
        self.fail(429,self.auth.pair,code,"Phone")
    def test_atomic_exchange(self):
        code=self.auth.pair_code()["code"]
        def attempt(_):
            try: return self.auth.pair(code,"Phone")
            except APIError as e: return e.status
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            result=list(pool.map(attempt,range(4)))
        self.assertEqual(sum(isinstance(x,dict) for x in result),1)
    def test_auth_expiry(self):
        result=self.pair()
        with patch("bridge.time.time",return_value=time.time()+91*86400):
            self.fail(401,self.auth.authenticate,"Bearer "+result["token"])
    def test_snapshot_allowlist_and_symlink(self):
        (self.root/"p/agents/z.json").symlink_to(self.root/"p/agents/a.json")
        snap=self.store.snapshot()
        self.assertEqual(len(snap["projects"][0]["agents"]),2)
        self.assertNotIn("privateThought",str(snap))
        self.assertEqual(len(snap["projects"][0]["profiles"]),1)
    def test_agent_relay_gates(self):
        q=self.store.send("p","a",False," hello ")
        self.assertEqual(q["status"],"queued")
        mid=q["id"]
        rid=str(uuid.uuid4())
        reply={"id":rid,"projectID":"p","agentID":"a","author":"agent","body":"Actual reply","createdAt":iso(),"replyTo":mid,"coordinatorID":"c"}
        self.add(f"p/messages/a/{rid}.json",reply)
        self.assertEqual(len(self.store.agent_messages("p","a")),1)
        self.add(f"p/delivery/a/{mid}.json",{"id":mid,"projectID":"p","agentID":"a","coordinatorID":"wrong","forwardedAt":iso()})
        self.assertEqual(self.store.agent_messages("p","a")[0]["status"],"queued")
        self.add(f"p/delivery/a/{mid}.json",{"id":mid,"projectID":"p","agentID":"a","coordinatorID":"c","forwardedAt":iso()})
        self.assertEqual(self.store.agent_messages("p","a")[0]["status"],"awaitingRelay")
        self.add(f"p/relay/a/{mid}.json",{"id":mid,"projectID":"p","agentID":"a","coordinatorID":"c","replyID":rid,"relayedAt":iso()})
        self.assertEqual({m["status"] for m in self.store.agent_messages("p","a")},{"answered"})
        self.assertEqual(len(self.store.agent_messages("p","a")),2)
    def test_profile_transfer_and_relay(self):
        q=self.store.send("p","r",True,"Question")
        mid=q["id"]
        rid=str(uuid.uuid4())
        self.add(f"p/profile-transfers/r/{mid}.json",{"id":mid,"projectID":"p","profileID":"r","coordinatorID":"c","agentID":"a","transferredAt":iso()})
        self.assertEqual(self.store.profile_messages("p","r")[0]["status"],"queued")
        self.add(f"p/messages/a/{mid}.json",{"id":mid,"projectID":"p","agentID":"a","author":"user","body":"Question","createdAt":iso(),"replyTo":None,"coordinatorID":"c"})
        self.assertEqual(self.store.profile_messages("p","r")[0]["status"],"transferred")
        self.add(f"p/messages/a/{rid}.json",{"id":rid,"projectID":"p","agentID":"a","author":"agent","body":"Actual","createdAt":iso(),"replyTo":mid,"coordinatorID":"c"})
        self.add(f"p/delivery/a/{mid}.json",{"id":mid,"projectID":"p","agentID":"a","coordinatorID":"c","forwardedAt":iso()})
        self.assertEqual(len(self.store.profile_messages("p","r")),1)
        self.add(f"p/relay/a/{mid}.json",{"id":mid,"projectID":"p","agentID":"a","coordinatorID":"c","replyID":rid,"relayedAt":iso()})
        self.assertEqual(len(self.store.profile_messages("p","r")),2)
    def test_write_symlink_and_invalid_target(self):
        other=self.base/"outside"
        other.mkdir()
        (self.root/"p/messages").symlink_to(other,target_is_directory=True)
        with self.assertRaises(OSError):
            self.store.send("p","a",False,"must not escape")
        self.assertEqual(list(other.iterdir()),[])
        self.fail(404,self.store.send,"..","a",False,"no")
    def test_concurrent_target_quota(self):
        def attempt(i):
            try: return self.auth.queue_message(self.store,"p","a",False,f"Fixture {i}")
            except APIError as e: return e.status
        with patch("bridge.MAX_TARGET_FILES",3):
            with concurrent.futures.ThreadPoolExecutor(8) as pool:
                results=list(pool.map(attempt,range(12)))
        self.assertEqual(sum(isinstance(x,dict) for x in results),3)
        self.assertEqual(results.count(429),9)
        self.assertEqual(len(self.store.agent_messages("p","a")),3)
    def test_global_reservation_quota(self):
        with patch("bridge.MAX_REMOTE_WRITES",2):
            self.auth.queue_message(self.store,"p","a",False,"one")
            self.auth.queue_message(self.store,"p","r",True,"two")
            self.fail(429,self.auth.queue_message,self.store,"p","c",False,"three")
    def test_old_local_history_window_remains_readable(self):
        # Existing local records can be much larger than the bridge write quota.
        for i in range(520):
            mid=str(uuid.uuid4())
            self.add(f"p/messages/a/{mid}.json",{"id":mid,"projectID":"p","agentID":"a","author":"user","body":str(i),"createdAt":iso(100000+i),"replyTo":None,"coordinatorID":"c"})
        messages=self.store.agent_messages("p","a")
        self.assertEqual(len(messages),100)
        self.assertEqual(messages[0]["body"],"420")
        self.assertEqual(messages[-1]["body"],"519")
        self.fail(429,self.auth.queue_message,self.store,"p","a",False,"blocked")
        self.assertEqual(len(self.store.agent_messages("p","a")),100)
    def test_global_chat_claim_and_real_reply(self):
        self.assertEqual(self.store.global_messages(),{"coordinator":None,"messages":[]})
        q=self.auth.queue_global(self.store,"  Create a project  ")
        mid=q["id"]
        rid=str(uuid.uuid4())
        self.assertEqual(q["body"],"Create a project")
        self.assertEqual(q["status"],"queued")
        self.assertEqual(len(self.store.projects()),1)
        self.add(".coordinator/coordinator.json",{"id":"local-worker","displayName":"Coordinator","provider":"codex","model":"unknown","status":"ready","updatedAt":iso(),"privateThought":"not exposed"})
        answer={"id":rid,"requestID":mid,"coordinatorID":"local-worker","author":"agent","body":"Real approved result","createdAt":iso(),"replyTo":mid}
        self.add(f".coordinator/replies/{mid}.json",answer)
        self.assertEqual(len(self.store.global_messages()["messages"]),1)
        self.add(f".coordinator/claims/{mid}.json",{"id":mid,"coordinatorID":"wrong","claimedAt":iso()})
        self.assertEqual(self.store.global_messages()["messages"][0]["status"],"delivered")
        self.assertEqual(len(self.store.global_messages()["messages"]),1)
        self.add(f".coordinator/claims/{mid}.json",{"id":mid,"coordinatorID":"local-worker","claimedAt":iso()})
        chat=self.store.global_messages()
        self.assertEqual(len(chat["messages"]),2)
        self.assertEqual([m["status"] for m in chat["messages"]],["answered","answered"])
        self.assertEqual(chat["messages"][1]["body"],"Real approved result")
        self.assertNotIn("privateThought",str(chat))
        # Historical reply survives local coordinator rotation.
        self.add(".coordinator/coordinator.json",{"id":"new-worker","displayName":"Coordinator","provider":"codex","model":"unknown","status":"ready","updatedAt":iso()})
        self.assertEqual(len(self.store.global_messages()["messages"]),2)
    def test_global_symlink_and_quota(self):
        outside=self.base/"outside"
        outside.mkdir()
        (self.root/".coordinator").symlink_to(outside,target_is_directory=True)
        with self.assertRaises((OSError,ValueError)):
            self.auth.queue_global(self.store,"cannot escape")
        self.assertEqual(list(outside.iterdir()),[])
        (self.root/".coordinator").unlink()
        with patch("bridge.MAX_TARGET_FILES",1):
            self.auth.queue_global(self.store,"one")
            self.fail(429,self.auth.queue_global,self.store,"two")
        self.assertEqual(len(self.store.global_messages()["messages"]),1)
    def test_global_cli(self):
        args=[sys.executable,"-I",str(Path(__file__).with_name("bridge.py")),
              "--root",str(self.root),"--state-dir",str(self.base/"private")]
        result=subprocess.run(args+["global-send"],input=json.dumps({"body":"Local Mac"}).encode(),capture_output=True,check=True)
        self.assertEqual(json.loads(result.stdout)["message"]["status"],"queued")
        result=subprocess.run(args+["global-read"],capture_output=True,check=True)
        self.assertEqual(json.loads(result.stdout)["messages"][0]["body"],"Local Mac")
        rejected=subprocess.run(args+["global-send"],input=b'{"body":"bad","path":"../escape"}',capture_output=True)
        self.assertNotEqual(rejected.returncode,0)
        self.assertEqual(len(self.store.global_messages()["messages"]),1)
    def test_http(self):
        # Ephemeral port allowed only in direct tests; CLI restricts service to 8765.
        with Bridge(self.store,self.auth,{"127.0.0.1","mac.example.ts.net"},0) as server:
            self.assertEqual(server.server_address[0],"127.0.0.1")
            thread=threading.Thread(target=server.serve_forever)
            thread.start()
            try:
                def request(method,path,body=None,token=None,host="127.0.0.1",extra=None):
                    conn=http.client.HTTPConnection("127.0.0.1",server.server_port,timeout=5)
                    headers={"Host":host}
                    if extra: headers.update(extra)
                    if token: headers["Authorization"]="Bearer "+token
                    if body is not None: headers["Content-Type"]="application/json"
                    conn.request(method,path,body=json.dumps(body) if body is not None else None,headers=headers)
                    resp=conn.getresponse()
                    result=resp.status,json.loads(resp.read())
                    conn.close()
                    return result
                self.assertEqual(request("GET","/v1/health"),(200,{"ok":True}))
                self.assertEqual(request("GET","/v1/snapshot")[0],401)
                self.assertEqual(request("GET","/v1/coordinator/messages")[0],401)
                self.assertEqual(request("POST","/v1/coordinator/messages",{"body":"not allowed"})[0],401)
                self.assertEqual(request("GET","/v1/health",host="evil.test")[0],400)
                self.assertEqual(request("GET","/v1/health",extra={"Origin":"https://evil.test"})[0],400)
                code=self.auth.pair_code()["code"]
                status,pair=request("POST","/v1/pair",{"code":code,"deviceName":"Phone"})
                self.assertEqual(status,200)
                token=pair["token"]
                self.assertEqual(request("GET","/v1/snapshot",token=token,host="mac.example.ts.net")[0],200)
                for path in ("/v1/projects/../agents/a/messages","/v1/projects/%2e%2e/agents/a/messages","//v1/snapshot"):
                    self.assertEqual(request("GET",path,token=token)[0],400)
                global_route="/v1/coordinator/messages"
                status,data=request("POST",global_route,{"body":"global queue"},token)
                self.assertEqual(status,202)
                self.assertEqual(data["message"]["status"],"queued")
                self.assertEqual(request("GET",global_route,token=token)[1]["messages"][0]["body"],"global queue")
                self.assertEqual(request("POST",global_route,{"body":"bad","path":"outside"},token)[0],400)
                self.assertEqual(request("POST","/v1/coordinator/claims",{"body":"not allowed"},token)[0],404)
                self.assertEqual(request("POST","/v1/projects/.coordinator/agents/a/messages",{"body":"not allowed"},token)[0],404)
                route="/v1/projects/p/agents/a/messages"
                status,data=request("POST",route,{"body":"queued remotely"},token)
                self.assertEqual(status,202)
                self.assertEqual(data["message"]["status"],"queued")
                self.assertEqual(request("GET",route,token=token)[1]["messages"][0]["body"],"queued remotely")
                self.assertEqual(request("POST","/v1/logout",{},token)[0],200)
                self.assertEqual(request("GET",route,token=token)[0],401)
            finally:
                server.shutdown()
                thread.join()
if __name__=="__main__":
    unittest.main()
