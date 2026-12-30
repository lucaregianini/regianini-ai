"""Run: python3 tests/coding_test.py"""
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path[:0] = [str(Path(__file__).parent), str(Path(__file__).parent.parent)]
import ai
import coding
import mock_ollama

PC = {"id": "pc", "name": "PC"}
MAC = {"id": "mac1", "name": "MacBook", "code": True}
PHONE = {"id": "phone1", "name": "iPhone", "code": True}
GUEST = {"id": "guest1", "name": "Family iPhone"}
ECHO = "Write-Output hello" if os.name == "nt" else "echo hello"
SLOW = "Start-Sleep 60" if os.name == "nt" else "sleep 60"


def script(*steps):
    return "SCRIPT\n" + "\n".join(json.dumps(s) for s in steps)


class CodingTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ollama = ThreadingHTTPServer(("127.0.0.1", 0), mock_ollama.Handler)
        threading.Thread(target=cls.ollama.serve_forever, daemon=True).start()
        ai.OLLAMA_URL = f"http://127.0.0.1:{cls.ollama.server_port}"

    @classmethod
    def tearDownClass(cls):
        cls.ollama.shutdown()
        cls.ollama.server_close()

    def setUp(self):
        temp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(temp.cleanup)
        self.data, self.project = Path(temp.name).resolve() / "data", Path(temp.name).resolve() / "project"
        self.project.mkdir()
        (self.project / "a.txt").write_bytes(b"one\r\ntwo\r\n")
        (self.project.parent / "outside.txt").write_text("private")
        self.c = coding.Coding(self.data, "PC")
        self.c.folders = [str(self.project)]  # add_folder refuses temp folders on Windows, they are in AppData

        self.addCleanup(self.quiet)

    def quiet(self):
        """Titles are still being written after a session ends."""
        end = time.time() + 5
        while time.time() < end and any(not s["named"] for s in self.c.sessions.values()):
            time.sleep(0.02)

    def start(self, *steps, mode="ask", device=PC, computer="pc", folder=None):
        return self.c.create(device, {"computer": computer, "folder": folder or str(self.project), "text": script(*steps), "mode": mode})["id"]

    def until(self, ident, state, device=PC):
        end = time.time() + 20
        while time.time() < end:
            s = self.c.watch(device, ident, 0, 0)
            if s["session"]["state"] == state:
                return s
            time.sleep(0.02)
        self.fail(f"never {state}: {s}")

    def answer(self, ident, allow, device=PC, always=False):
        s = self.until(ident, "asking", device)
        item = next(i for i in s["items"] if i.get("state") == "asking")
        self.c.answer(device, {"id": ident, "item": item["id"], "allow": allow, "always": always})
        return item

    def tools(self, s):
        return [i for i in s["items"] if i["kind"] == "tool"]

    def told(self, ident):
        return [m["content"] for m in self.c.sessions[ident]["messages"] if m["role"] == "tool"]

    def test_changes_wait_for_a_yes_and_can_be_undone(self):
        i = self.start(["read_file", {"path": "a.txt"}], ["edit_file", {"path": "a.txt", "old_text": "two", "new_text": "dois"}])
        item = self.answer(i, True)
        self.assertIn("+dois", item["diff"])
        s = self.until(i, "idle")
        self.assertEqual((self.project / "a.txt").read_bytes(), b"one\r\ndois\r\n")  # line endings stay
        edit = self.tools(s)[-1]
        self.assertTrue(edit["canUndo"])
        self.assertNotIn("_before", edit)
        self.c.undo(PC, {"id": i, "item": edit["id"]})
        self.assertEqual((self.project / "a.txt").read_bytes(), b"one\r\ntwo\r\n")
        self.assertRaises(ValueError, self.c.undo, PC, {"id": i, "item": edit["id"]})

    def test_pictures_can_be_looked_at_again(self):
        req = {"computer": "pc", "folder": str(self.project), "text": script({"say": "ok"}), "names": ["a.pdf", "Photo", "Photo"], "images": ["page1", "page2", "one", "two"], "photos": [-1, 2, 3]}
        ident = self.c.create(PC, req)["id"]
        item = self.until(ident, "idle")["items"][0]
        self.assertEqual(item["photos"], [-1, 2, 3])
        self.assertNotIn("_message", item)
        self.assertEqual([self.c.picture(PHONE, ident, item["id"], n) for n in (2, 3)], ["one", "two"])
        for wrong in (-1, 0, 9):  # only what is shown as a photo
            self.assertRaises(ValueError, self.c.picture, PC, ident, item["id"], wrong)
        self.assertRaises(KeyError, self.c.picture, GUEST, ident, item["id"], 2)
        self.quiet()
        self.assertEqual(coding.Coding(self.data, "PC").picture(PC, ident, item["id"], 3), "two")
        self.c.say(PC, {"id": ident, "text": script({"say": "ok"}), "names": ["Photo"], "images": ["three"], "photos": [7]})
        self.assertNotIn("photos", self.until(ident, "idle")["items"][-2])

    def test_no_means_no(self):
        i = self.start(["write_file", {"path": "new/b.txt", "content": "x"}], ["run_command", {"command": ECHO}])
        self.answer(i, False)
        self.answer(i, False)
        s = self.until(i, "idle")
        self.assertFalse((self.project / "new").exists())
        self.assertEqual([t["state"] for t in self.tools(s)], ["refused", "refused"])
        self.assertIn("said no", self.told(i)[0])

    def test_edit_mode_never_covers_commands(self):
        i = self.start(["write_file", {"path": "b.txt", "content": "x"}], ["run_command", {"command": ECHO}], ["run_command", {"command": ECHO}], ["run_command", {"command": ECHO + " more"}], mode="edits")
        item = self.answer(i, True, always=True)
        self.assertEqual(item["command"], ECHO)
        self.assertEqual((self.project / "b.txt").read_text(), "x")
        item = self.answer(i, False)  # the same command again went through, another one asks
        self.assertEqual(item["command"], ECHO + " more")
        s = self.until(i, "idle")
        self.assertEqual([t["state"] for t in self.tools(s)], ["done", "done", "done", "refused"])
        self.assertIn("hello", self.tools(s)[1]["output"])
        self.assertTrue(self.tools(s)[0]["canUndo"])
        self.c.undo(PC, {"id": i, "item": self.tools(s)[0]["id"]})
        self.assertFalse((self.project / "b.txt").exists())

    def test_auto_runs_safe_steps_and_asks_about_the_rest(self):
        asks = ["rm b.txt", "git push", "npm install x", ECHO + " > ../out.txt", "cat *", "type .env", ECHO + " unsure", ECHO + " garbled"]
        i = self.start(["write_file", {"path": "b.txt", "content": "x"}], ["run_command", {"command": ECHO}], ["run_command", {"command": ECHO, "needs_internet": True}],
                       *[["run_command", {"command": c}] for c in asks], mode="auto")
        for command in [ECHO, *asks]:
            self.assertEqual(self.answer(i, False)["command"], command)
            while self.c.sessions[i]["state"] == "asking":
                time.sleep(0.01)
        s = self.until(i, "idle")
        self.assertEqual([t["state"] for t in self.tools(s)], ["done", "done"] + ["refused"] * 9)
        self.assertTrue(self.tools(s)[0]["canUndo"])

    def test_auto_asks_when_the_model_cannot_be_reached(self):
        real, ai.is_safe = ai.is_safe, lambda *_: (_ for _ in ()).throw(ai.AIError("gone"))
        self.addCleanup(setattr, ai, "is_safe", real)
        i = self.start(["run_command", {"command": ECHO}], mode="auto")
        self.answer(i, False)
        self.until(i, "idle")

    def test_full_access_never_asks_but_keeps_the_limits(self):
        (self.project / ".env").write_text("hunter2")
        (self.project / "gone.txt").write_text("x")
        remove = "Remove-Item gone.txt" if os.name == "nt" else "rm gone.txt"
        i = self.start(["write_file", {"path": "b.txt", "content": "x"}], ["run_command", {"command": remove}], ["read_file", {"path": ".env"}],
                       ["write_file", {"path": "../outside.txt", "content": "hacked"}], ["write_file", {"path": ".git/config", "content": "evil"}], mode="full")
        s = self.until(i, "idle")
        self.assertEqual([t["state"] for t in self.tools(s)], ["done", "done"])
        self.assertFalse((self.project / "gone.txt").exists())
        self.assertNotIn("hunter2", "".join(self.told(i)))
        self.assertEqual((self.project.parent / "outside.txt").read_text(), "private")

    def test_changing_the_mode_answers_what_was_waiting(self):
        i = self.start(["write_file", {"path": "b.txt", "content": "x"}], ["run_command", {"command": ECHO}], ["run_command", {"command": ECHO + " 2"}])
        self.until(i, "asking")
        self.c.set_mode(PC, {"id": i, "mode": "edits"})  # the change goes through, the command still asks
        while self.c.sessions[i]["items"][-1].get("command") != ECHO:
            time.sleep(0.01)
        self.assertEqual(self.answer(i, True)["command"], ECHO)
        while self.c.sessions[i]["items"][-1].get("command") != ECHO + " 2":
            time.sleep(0.01)
        self.until(i, "asking")
        self.c.set_mode(PC, {"id": i, "mode": "full"})
        self.assertEqual([t["state"] for t in self.tools(self.until(i, "idle"))], ["done"] * 3)
        self.c.set_mode(PC, {"id": i, "mode": "something else"})
        self.assertEqual(self.c.sessions[i]["mode"], "ask")  # anything unknown is the careful one

    def test_nothing_outside_the_folder(self):
        paths = ["../outside.txt", str(self.project.parent / "outside.txt"), "x/../../outside.txt", "..\\outside.txt"]
        if os.name != "nt":
            (self.project / "link").symlink_to(self.project.parent)
            paths.append("link/outside.txt")
        steps = [["read_file", {"path": p}] for p in paths] + [["write_file", {"path": p, "content": "hacked"}] for p in paths]
        steps += [["search_files", {"text": "private", "path": ".."}], ["list_files", {"path": ".."}]]
        i = self.start(*steps, mode="edits")
        self.until(i, "idle")
        self.assertEqual(len(self.told(i)), len(steps))
        for text in self.told(i):
            self.assertIn("That didn't work", text)
            self.assertNotIn("private", text)
        self.assertEqual((self.project.parent / "outside.txt").read_text(), "private")

    def test_keys_and_git_internals_stay_closed(self):
        (self.project / ".git").mkdir()
        for name in (".env", "AuthKey.p8", "secrets.yaml"):
            (self.project / name).write_text("hunter2")
        i = self.start(["read_file", {"path": ".env"}], ["read_file", {"path": "./x/../.env"}], ["read_file", {"path": "AuthKey.p8"}], ["search_files", {"text": "hunter2"}],
                       ["write_file", {"path": ".git/hooks/pre-commit", "content": "evil"}], mode="edits")
        self.until(i, "idle")
        self.assertNotIn("hunter2", "".join(self.told(i)))
        self.assertFalse((self.project / ".git/hooks").exists())

    def test_wrong_edits_change_nothing(self):
        (self.project / "twice.txt").write_text("x x")
        i = self.start(["edit_file", {"path": "twice.txt", "old_text": "x", "new_text": "y"}], ["edit_file", {"path": "a.txt", "old_text": "nope", "new_text": "y"}],
                       ["edit_file", {"path": "a.txt"}], ["made_up", {}], ["read_file", {"path": "gone.txt"}], mode="edits")
        self.until(i, "idle")
        self.assertIn("2 times", self.told(i)[0])
        self.assertEqual(len(self.told(i)), 5)
        self.assertEqual((self.project / "twice.txt").read_text(), "x x")

    def test_stop_ends_a_command(self):
        i = self.start(["run_command", {"command": SLOW}])
        self.answer(i, True)
        time.sleep(0.4)
        began = time.time()
        self.c.stop(PC, {"id": i})
        s = self.until(i, "idle")
        self.assertLess(time.time() - began, 8)
        self.assertEqual(s["items"][-1]["text"], "Stopped.")
        self.c.say(PC, {"id": i, "text": "hello"})
        s = self.until(i, "idle")
        self.assertEqual(s["items"][-1]["kind"], "say")  # it can go on afterwards

    def test_stop_while_waiting_for_a_yes(self):
        i = self.start(["run_command", {"command": ECHO}])
        self.until(i, "asking")
        self.c.stop(PC, {"id": i})
        self.assertEqual(self.tools(self.until(i, "idle"))[0]["state"], "stopped")

    def test_who_may_use_what(self):
        i = self.start(["list_files", {}])
        self.until(i, "idle")
        self.assertEqual(self.c.overview(GUEST), {"allowed": False, "computers": [], "sessions": []})
        for do in (lambda: self.c.watch(GUEST, i, 0, 0), lambda: self.c.say(GUEST, {"id": i, "text": "x"}), lambda: self.c.delete(GUEST, {"id": i}), lambda: self.c.stop(GUEST, {"id": i})):
            self.assertRaises(KeyError, do)
        self.assertRaises(PermissionError, self.start, ["list_files", {}], device=GUEST)
        self.assertEqual(len(self.c.overview(PHONE)["sessions"]), 1)
        self.assertRaises(ValueError, self.start, ["list_files", {}], device=PHONE, folder=str(self.project.parent))
        # A Mac that isn't turned on can't even work on itself.
        off = {**MAC, "code": False}
        self.assertRaises(PermissionError, self.c.poll, off, {"folders": ["/p"], "remote": True})
        self.assertEqual(self.c.overview(off), {"allowed": False, "computers": [], "sessions": []})
        # The phone sees a Mac only when the Mac says so.
        self.c.poll(MAC, {"folders": ["/p"], "remote": False})
        self.assertEqual([c["id"] for c in self.c.overview(MAC)["computers"]], ["pc", "mac1"])
        self.assertEqual(self.c.overview(off)["allowed"], False)  # turned off again
        self.assertRaises(PermissionError, self.start, ["list_files", {}], device=off, computer="mac1")
        self.assertEqual([c["id"] for c in self.c.overview(PHONE)["computers"]], ["pc"])
        self.c.poll(MAC, {"folders": ["/p"], "remote": True})
        self.assertEqual([c["id"] for c in self.c.overview(PHONE)["computers"]], ["pc", "mac1"])
        self.assertEqual(self.c.overview(GUEST)["computers"], [])

    def test_work_lost_on_a_broken_connection_is_handed_out_again(self):
        def ask(wait, **more):
            return self.c.poll(MAC, {"folders": [str(self.project)], "remote": True, "wait": wait, **more})
        ask(0)
        dead = []
        old = threading.Thread(target=lambda: dead.append(ask(20)))
        old.start()
        time.sleep(0.2)
        new = []
        threading.Thread(target=lambda: new.append(ask(20))).start()
        old.join(2)
        self.assertEqual(dead, [{"jobs": [], "cancel": []}])  # the older one gave way
        i = self.start(["read_file", {"path": "a.txt"}], device=MAC, computer="mac1")
        end = time.time() + 5
        while not new and time.time() < end:
            time.sleep(0.05)
        job = new[0]["jobs"][0]
        self.assertEqual(ask(0, working=[job["id"]])["jobs"], [])
        time.sleep(2.2)
        self.assertEqual(ask(0, working=[job["id"]])["jobs"], [])  # still busy with it
        self.assertEqual(ask(0)["jobs"], [job])  # never arrived
        done = [job]
        while self.c.watch(MAC, i, 0, 0)["session"]["state"] != "idle" and time.time() < end + 10:
            done = ask(0.2, results=[{"id": j["id"], "text": "one", "hash": "x"} for j in done])["jobs"]
        self.until(i, "idle", device=MAC)

    def test_a_mac_does_its_own_work_and_the_phone_steers_it(self):
        worker, stop, jobs = coding.ThisPC(), threading.Event(), []

        def mac():
            results = []
            while not stop.is_set():
                out = self.c.poll(MAC, {"folders": [str(self.project)], "remote": True, "wait": 0.2, "results": results})
                results = []
                for job in out["jobs"]:
                    jobs.append(job["op"])
                    try:
                        results.append({"id": job["id"], **worker.do(job["op"], job["folder"], job["args"])})
                    except coding.ToolError as e:
                        results.append({"id": job["id"], "error": str(e)})
        thread = threading.Thread(target=mac)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(stop.set)
        time.sleep(0.1)
        i = self.start(["read_file", {"path": "a.txt"}], ["write_file", {"path": "c.txt", "content": "from the phone"}], device=PHONE, computer="mac1")
        self.answer(i, True, device=PHONE)
        s = self.until(i, "idle", MAC)
        self.assertEqual((self.project / "c.txt").read_text(), "from the phone")
        self.assertEqual(s["session"]["title"], "Weekend Plan") if s["session"]["title"] != " ".join(script().split()) else None
        self.assertIn("write", jobs)
        # Results from another device are ignored, and a Mac that went away is reported.
        stop.set()
        thread.join()
        self.c.macs["mac1"]["seen"] = 0
        i = self.start(["read_file", {"path": "a.txt"}], device=PHONE, computer="mac1")
        self.until(i, "idle", PHONE)
        self.assertIn("isn't reachable", self.told(i)[0])

    def test_sessions_survive_a_restart(self):
        i = self.start(["run_command", {"command": ECHO}])
        self.until(i, "asking")
        rev = self.c.sessions[i]["rev"]
        again = coding.Coding(self.data, "PC")
        s = again.watch(PC, i, 0, 0)
        self.assertEqual(s["session"]["state"], "idle")
        self.assertEqual(self.tools(s)[0]["state"], "stopped")
        self.assertGreater(s["rev"], rev)
        self.c.stop(PC, {"id": i})

    def test_whole_disks_and_private_folders_are_refused(self):
        for folder in (str(Path.home()), str(Path.home().parent), Path.home().anchor, "relative", "/does/not/exist", str(Path.home() / ".ssh")):
            self.assertRaises(ValueError, self.c.add_folder, folder)

    def test_long_sessions_fit(self):
        messages = [{"role": "user", "content": "first"}]
        for n in range(60):
            messages += [{"role": "assistant", "content": "", "tool_calls": [{"function": {"name": "read_file", "arguments": {"path": "a"}}}]}, {"role": "tool", "tool_name": "read_file", "content": "x" * 9000}]
        messages += [{"role": "user", "content": "last"}]
        out = coding.trim(messages, 20000)
        self.assertLessEqual(sum(map(coding.size, out)), 20000)
        self.assertEqual(out[-1]["content"], "last")
        self.assertEqual(messages[2]["content"], "x" * 9000)  # the saved session is untouched


if __name__ == "__main__":
    unittest.main()
