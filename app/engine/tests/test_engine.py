#!/usr/bin/env python3
"""Engine tests with REAL deletion, only ever inside a sandboxed throwaway home.

Every run goes through sandbox-exec, which denies any write outside the box and
blocks sudo, osascript, launchctl and /usr/bin/trash. The sandbox is checked
before Mole code runs; without it the tests refuse to start.
"""
import os, plistlib, shutil, signal, subprocess, sys, tempfile, time, unittest

HERE = os.path.realpath(os.path.dirname(__file__))
ENGINE = os.path.join(HERE, "..", "purge-engine.sh")
if HERE.startswith(("/private/", "/tmp/", "/var/")):
    sys.exit("tests must not live in a temp root: Mole treats those as always deletable")


def decode(raw):
    f, i, out = raw.split(b"\0")[:-1], 0, []
    while i < len(f):
        n = int(f[i + 1])
        out.append([x.decode() for x in [f[i], *f[i + 2:i + 2 + n]]])
        i += 2 + n
    return out


class Box(unittest.TestCase):
    def setUp(self):
        self.box = tempfile.mkdtemp(prefix="tmp-box.", dir=HERE)
        self.canary = tempfile.mkdtemp(prefix="tmp-canary.", dir=HERE)
        self.home = os.path.join(self.box, "home")
        for d in ("home/Library/Caches", "home/Library/Logs", "home/Downloads", "home/Documents", "home/.Trash", "tmp", "req", "stub"):
            os.makedirs(os.path.join(self.box, d))
        self.write(os.path.join(self.canary, "f"), b"keep")
        self.stublog = os.path.join(self.box, "stub.log")
        for c in ("docker", "podman", "npm", "pnpm", "go", "cargo", "rustup", "gem", "mise", "uv", "conda", "tmutil", "defaults", "open", "diskutil", "launchctl", "mdfind", "xcrun"):
            p = os.path.join(self.box, "stub", c)
            self.write(p, b'#!/bin/bash\nprintf "%s %s\\n" "${0##*/}" "$*" >> "$STUB_LOG"\nexit 97\n')
            os.chmod(p, 0o755)
        self.env = {"HOME": self.home, "CFFIXED_USER_HOME": self.home, "TMPDIR": os.path.join(self.box, "tmp"), "USER": "fixture", "LOGNAME": "fixture",
                    "TERM": "dumb", "NO_COLOR": "1", "LANG": "en_US.UTF-8", "STUB_LOG": self.stublog, "MOLE_LSREGISTER_PATH": "",
                    "PATH": os.path.join(self.box, "stub") + ":/usr/bin:/bin:/usr/sbin:/sbin"}
        subprocess.run(self.boxed(["/bin/rm", "-rf", os.path.join(self.canary, "f")]), env=self.env, stderr=subprocess.DEVNULL)
        if not os.path.exists(os.path.join(self.canary, "f")):
            sys.exit("SANDBOX NOT EFFECTIVE, refusing to test deletion")

    def tearDown(self):
        with open(os.path.join(self.canary, "f")) as f:
            self.assertEqual(f.read(), "keep")
        shutil.rmtree(self.box, ignore_errors=True)
        shutil.rmtree(self.canary, ignore_errors=True)

    def boxed(self, argv):
        return ["/usr/bin/sandbox-exec", "-D", "BOX=" + self.box, "-f", os.path.join(HERE, "purge-test.sb"), *argv]

    def write(self, path, data=b"x" * 40000, age_days=0):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
        if age_days:
            t = time.time() - age_days * 86400
            os.utime(path, (t, t))
        return path

    def h(self, *p):
        return os.path.join(self.home, *p)

    def start(self, cmd, mode="preview", fields=(), env=None, cwd=None):
        req = tempfile.mkdtemp(dir=os.path.join(self.box, "req"))
        with open(os.path.join(req, "request"), "wb") as f:
            f.write(b"".join(x.encode() + b"\0" for x in fields))
        if hasattr(self, "err"):
            self.err.close()
        self.err = open(os.path.join(req, "stderr"), "w+b")
        return subprocess.Popen(self.boxed(["/bin/bash", "--noprofile", "--norc", ENGINE, cmd, mode, os.path.join(req, "request")]),
                                env={**self.env, **(env or {})}, cwd=cwd or self.home, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=self.err)

    def run_engine(self, cmd, mode="preview", fields=(), env=None, ok=True):
        p = self.start(cmd, mode, fields, env)
        out, _ = p.communicate(timeout=280)
        self.err.seek(0)
        log = self.err.read().decode(errors="replace")
        r = decode(out)
        if ok:
            self.assertEqual((r[-1][:2] if r else None, p.returncode), (["end", "ok"], 0), log[-3000:])
        return r

    def items(self, cmd):
        time.sleep(1.1)  # a file from the same second counts as changed since the scan
        return {r[3]: r for r in self.run_engine(cmd) if r[0] == "item"}

    @staticmethod
    def results(records):
        return {r[1]: r[2] for r in records if r[0] == "result"}

    def pairs(self, items, *paths):
        return [x for p in paths for x in (p, items[p][6])]

    def tree(self):
        skip = ("/Library/Logs/mole", "/.cache/mole", "/.config/mole")
        out = set()
        for d, dirs, files in os.walk(self.home):
            for n in files + dirs:
                p = os.path.join(d, n)
                if not any(self.home + s == p or p.startswith(self.home + s + "/") for s in skip) and p not in (self.h(".cache"), self.h(".config")):
                    out.add(p)
        return out


class Clean(Box):
    def test_full_cycle(self):
        """One scan, then preview and live with every way an item can be wrong."""
        c = self.h("Library/Caches")
        names = ["org.demo.gone", "org.demo.unticked", "org.demo.replaced", "org.demo.linked", "org.demo.vanished", "org.demo.späß 'q' $(touch pwn) [x]*"]
        paths = {n: os.path.join(c, n) for n in names}
        for p in paths.values():
            self.write(os.path.join(p, "data.bin"))
        precious = self.write(self.h("Documents/precious/letter.txt"))
        before = self.tree()
        items = self.items("scan-clean")
        self.assertEqual(self.tree(), before, "a scan must not change anything")
        for p in paths.values():
            self.assertIn(p, items)
            self.assertEqual(items[p][7], "", items[p])
        self.assertFalse([p for p in items if p.startswith(self.h("Documents"))])

        ticked = [paths[n] for n in names if n != "org.demo.unticked"]
        req = self.pairs(items, *ticked)
        # preview: same path, nothing changes
        got = self.results(self.run_engine("remove-clean", "preview", req))
        self.assertEqual(got, {p: "would" for p in ticked})
        self.assertEqual(self.tree(), before)

        shutil.move(paths["org.demo.replaced"], paths["org.demo.replaced"] + ".old")
        self.write(os.path.join(paths["org.demo.replaced"], "new.bin"))
        shutil.rmtree(paths["org.demo.linked"])
        os.symlink(self.h("Documents/precious"), paths["org.demo.linked"])
        shutil.rmtree(paths["org.demo.vanished"])
        req += [self.h("Documents/precious"), "1:1|1:1", c, items[paths["org.demo.gone"]][6]]
        got = self.results(self.run_engine("remove-clean", "live", req))
        self.assertEqual(got[paths["org.demo.gone"]], "removed")
        self.assertEqual(got[paths[names[-1]]], "removed")
        for p in (paths["org.demo.replaced"], paths["org.demo.linked"], paths["org.demo.vanished"], self.h("Documents/precious"), c):
            self.assertEqual(got[p], "skipped", p)
        self.assertFalse(os.path.exists(paths["org.demo.gone"]))
        self.assertFalse(os.path.exists(paths[names[-1]]))
        for p in (paths["org.demo.unticked"], paths["org.demo.replaced"], precious):
            self.assertTrue(os.path.exists(p), p)
        self.assertTrue(os.path.islink(paths["org.demo.linked"]))
        self.assertFalse(os.path.exists(self.h("pwn")))
        # history: one real session with the real size, previews are not in it
        import json
        h = json.loads([r for r in self.run_engine("history") if r[0] == "json"][0][1])
        real = [s for s in h["sessions"] if s["command"] == "clean"]
        self.assertEqual([s["items"] for s in real], [2], h)
        self.assertNotEqual(real[0]["size"], "0B")

    def test_whitelisted_after_preview(self):
        p = self.h("Library/Caches/org.demo.keepme")
        self.write(os.path.join(p, "a"))
        items = self.items("scan-clean")
        self.write(self.h(".config/mole/whitelist"), (p + "\n").encode())
        got = self.results(self.run_engine("remove-clean", "live", self.pairs(items, p)))
        self.assertEqual(got[p], "skipped")
        self.assertTrue(os.path.exists(os.path.join(p, "a")))

    def test_trash_children_only(self):
        a, b = self.write(self.h(".Trash/a.bin")), self.write(self.h(".Trash/b.bin"))
        items = self.items("scan-trashcan")
        self.assertEqual({p: i[1] for p, i in items.items()}, {a: "trash", b: "trash"})
        late = self.write(self.h(".Trash/late.bin"))
        req = self.pairs(items, a)
        self.assertEqual(self.results(self.run_engine("remove-trashcan", "preview", req)), {a: "would"})
        self.assertTrue(os.path.exists(a))
        self.assertEqual(self.results(self.run_engine("remove-trashcan", "live", req)), {a: "removed"})
        self.assertEqual(sorted(os.listdir(self.h(".Trash"))), ["b.bin", "late.bin"])
        self.assertTrue(os.path.exists(late))

    def test_bad_requests_delete_nothing(self):
        a = self.write(self.h(".Trash/a.bin"))
        i = self.items("scan-trashcan")[a][6]
        for mode, req in (("live", []), ("live", [a]), ("live", ["", i]), ("live", [a + "/", i]), ("live", ["Trash/a.bin", i]), ("LIVE", [a, i]), ("", [a, i])):
            r = self.run_engine("remove-trashcan", mode, req, ok=False)
            self.assertEqual(r[-1][:2], ["end", "fail"], (mode, req))
        for p in (self.h("Library/../.Trash/a.bin"), self.h(".Trash//a.bin"), self.h(".trash/a.bin")):
            self.assertEqual(self.results(self.run_engine("remove-trashcan", "live", [p, i])), {p: "skipped"})
        self.assertTrue(os.path.exists(a))

    def test_hostile_environment(self):
        a = self.write(self.h(".Trash/a.bin"))
        env = {"MOLE_DRY_RUN": "0", "MOLE_UNINSTALL_MODE": "1", "MOLE_PURGE_YES": "1", "SUDO_USER": "root", "DRY_RUN": "false"}
        r = self.run_engine("scan-trashcan", "live", [], env)
        self.assertTrue([x for x in r if x[0] == "item"])
        self.assertTrue(os.path.exists(a))

    def test_cancel_stops(self):
        slow = os.path.join(self.box, "stub", "rm")
        self.write(slow, b'#!/bin/bash\nsleep 2\nexec /bin/rm "$@"\n')
        os.chmod(slow, 0o755)
        ps = [self.write(self.h(".Trash", f"{n}.bin")) for n in range(6)]
        items = self.items("scan-trashcan")
        p = self.start("remove-trashcan", "live", self.pairs(items, *ps))
        time.sleep(4)
        p.send_signal(signal.SIGTERM)
        out, _ = p.communicate(timeout=60)
        left = len(os.listdir(self.h(".Trash")))
        self.assertGreater(left, 0)
        self.assertNotIn(["end", "ok"], decode(out))
        time.sleep(4)
        self.assertEqual(len(os.listdir(self.h(".Trash"))), left, "nothing may be removed after a cancel")


    def test_changed_after_the_scan(self):
        """Content that arrived after the preview is never deleted. Only caches may change."""
        t = self.h(".Trash")
        self.write(t + "/dir/old.bin"), self.write(t + "/note.txt"), self.write(t + "/same/x")
        self.write(self.h("Library/Caches/org.demo.busy/a"))
        items, caches = self.items("scan-trashcan"), self.items("scan-clean")
        time.sleep(1.1)
        self.write(t + "/dir/new.bin"), self.write(t + "/note.txt", b"edited"), self.write(self.h("Library/Caches/org.demo.busy/b"))
        got = self.results(self.run_engine("remove-trashcan", "live", self.pairs(items, t + "/dir", t + "/note.txt", t + "/same")))
        self.assertEqual(got, {t + "/dir": "skipped", t + "/note.txt": "skipped", t + "/same": "removed"})
        busy = self.h("Library/Caches/org.demo.busy")
        self.assertEqual(self.results(self.run_engine("remove-clean", "live", self.pairs(caches, busy))), {busy: "removed"})

    def test_thousands_of_entries_finish_quickly(self):
        """Closing the report once reread the whole result list for every entry."""
        paths = [self.h("Library/Caches", f"org.demo.{n}", "x" * 80) for n in range(5000)]
        t = time.time()
        got = self.run_engine("remove-clean", "live", [x for p in paths for x in (p, "1:1|1:1|1")])
        self.assertEqual(self.results(got), dict.fromkeys(paths, "skipped"))
        self.assertEqual(sum(r[0] == "result" for r in got), 5000)
        self.assertLess(time.time() - t, 45)

    def test_no_temp_files_is_not_a_clean_mac(self):
        p = self.start("scan-clean", cwd="/")  # the sandbox locks every place bash tries
        self.assertEqual(decode(p.communicate(timeout=60)[0])[-1][:2], ["end", "fail"])

    def test_newline_name_blocks_only_itself(self):
        good, bad = self.h("Library/Caches/org.good"), self.h("Library/Caches/org.a\nb")
        self.write(good + "/x"), self.write(bad + "/x")
        items = self.items("scan-clean")
        self.assertNotEqual(items[bad][7], "")
        self.assertEqual(self.results(self.run_engine("remove-clean", "live", self.pairs(items, bad, good))), {bad: "skipped", good: "removed"})

    def slow_rm(self):
        self.write(os.path.join(self.box, "stub/rm"), b'#!/bin/bash\ncase "$*" in *home/*) : > "$TMPDIR/../hit"; sleep 2 ;; esac\nexec /bin/rm "$@"\n')
        os.chmod(os.path.join(self.box, "stub/rm"), 0o755)

    def cancel_during_first_removal(self, cmd, items, *paths):
        self.slow_rm()
        p = self.start(cmd, "live", self.pairs(items, *paths))
        for _ in range(600):
            if os.path.exists(os.path.join(self.box, "hit")) or p.poll() is not None:
                break
            time.sleep(0.05)
        time.sleep(0.3)
        p.send_signal(signal.SIGTERM)
        out, _ = p.communicate(timeout=60)
        r = decode(out)
        gone = {x for x in paths if not os.path.lexists(x)}
        self.assertEqual({k for k, v in self.results(r).items() if v == "removed"}, gone, "what is gone must be reported")
        self.assertEqual(len(gone), 1)
        self.assertNotIn(["end", "ok"], r)

    def test_cancel_reports_the_item_in_progress(self):
        ps = [self.write(self.h(".Trash", f"{n}.bin")) for n in range(3)]
        self.cancel_during_first_removal("remove-trashcan", self.items("scan-trashcan"), *ps)

    def test_cancel_reports_the_installer_in_progress(self):
        ps = [self.write(self.h("Downloads", f"{n}.dmg"), b"x" * 2_000_000) for n in range(3)]
        self.cancel_during_first_removal("remove-installer", self.items("scan-installer"), *ps)


class Projects(Box):
    def project(self, name, age):
        root = self.h("Projects", name)
        self.write(os.path.join(root, "package.json"), b"{}", age)
        self.write(os.path.join(root, "node_modules/m/i.js"), b"x" * 300000, age)
        for n in ("package-lock.json", "node_modules/.package-lock.json"):
            self.write(os.path.join(root, n), b'{"lockfileVersion": 3, "packages": {}}', age)
        self.write(os.path.join(root, ".gitignore"), b"node_modules\n", age)
        subprocess.run(["/usr/bin/git", "init", "-q", root], check=True, env=self.env)
        t = time.time() - age * 86400
        for d in ("node_modules/m", "node_modules", ""):
            os.utime(os.path.join(root, d), (t, t))
        return os.path.join(root, "node_modules")

    def purge(self, mode, req, main):
        """Mole keeps an item when its open-file probe is unsure, which happens
        whenever any process on the Mac exits at that moment. Only that may retry."""
        for _ in range(5):
            r = self.run_engine("remove-purge", mode, req)
            if not [x for x in r if x[0] == "result" and x[1] == main and "gerade nicht sicher" in x[4]]:
                break
        return self.results(r)

    def test_only_ticked(self):
        a, b, n = self.project("alt eins", 90), self.project("alt zwei", 90), self.project("neu", 0)
        items = self.items("scan-purge")
        self.assertEqual(set(items), {a, b, n})
        self.assertEqual(items[a][8], "")
        self.assertNotEqual(items[n][8], "")
        self.assertFalse(os.path.exists(self.h(".config/mole/purge_paths")), "a search must not write settings")
        before = self.tree()
        got = self.purge("preview", self.pairs(items, a), a)
        self.assertEqual((got, self.tree()), ({a: "would"}, before))
        forged = items[b][6].replace("|", "|9", 1)
        got = self.purge("live", self.pairs(items, a) + [b, forged, self.h("Projects"), "x"], a)
        self.assertEqual(got, {a: "removed", b: "skipped", self.h("Projects"): "skipped"})
        self.assertFalse(os.path.exists(a))
        self.assertTrue(os.path.exists(b) and os.path.exists(n) and os.path.exists(self.h("Projects/alt eins/package.json")))


    def test_crash_is_not_an_empty_result(self):
        self.write(self.h(".cache/mole/purge_stats"), b"0")
        os.chmod(self.h(".cache/mole/purge_stats"), 0o444)
        self.assertEqual(self.run_engine("scan-purge", ok=False)[-1][:2], ["end", "fail"])


class Installers(Box):
    def test_only_ticked(self):
        a, b, c = (self.write(self.h("Downloads", n), b"x" * 2_000_000) for n in ("A ü.dmg", "B.pkg", "C.dmg"))
        items = {p: i for p, i in self.items("scan-installer").items() if p.startswith(self.home)}
        self.assertEqual(set(items), {a, b, c})
        req = self.pairs(items, a, c)
        got = self.results(self.run_engine("remove-installer", "preview", req))
        self.assertEqual(got, {a: "would", c: "would"})
        self.write(c, b"y" * 2_000_001)
        got = self.results(self.run_engine("remove-installer", "live", req))
        self.assertEqual(got, {a: "removed", c: "skipped"})
        self.assertEqual(sorted(os.listdir(self.h("Downloads"))), ["B.pkg", "C.dmg"])


class Files(Box):
    def ident(self, p):
        s = os.lstat(p)
        return f"{s.st_dev}:{s.st_ino}:{int(s.st_mtime)}"

    def test_to_trash(self):
        a, b, k = self.write(self.h("Movies/film ü.mov")), self.write(self.h("Movies/other.mov")), self.write(self.h(".ssh/id_big"))
        link = self.h("Movies/link.mov")
        os.symlink(b, link)
        out = self.write(os.path.join(self.box, "outside.bin"))
        old = self.ident(b)
        self.write(b, b"z" * 10, age_days=3)
        req = [x for p in (a, k, link, out, self.h("Movies")) for x in (p, self.ident(p))] + [b, old]
        want = {a: "would", b: "skipped", k: "skipped", link: "skipped", out: "skipped", self.h("Movies"): "skipped"}
        self.assertEqual(self.results(self.run_engine("trash", "preview", req)), want)
        self.assertTrue(os.path.exists(a))
        self.write(self.h(".Trash/film ü.mov"), b"older")
        self.assertEqual(self.results(self.run_engine("trash", "live", req)), {**want, a: "removed"})
        self.assertFalse(os.path.exists(a))
        self.assertEqual(sorted(os.path.getsize(self.h(".Trash", n)) for n in os.listdir(self.h(".Trash"))), [5, 40000])
        self.assertTrue(os.path.exists(b) and os.path.exists(k) and os.path.exists(out))


class Found(Box):
    """Whole folders picked in the name search."""

    def fid(self, p):
        s = os.lstat(p)
        n = 1 + sum(len(d) + len([x for x in f if x != ".DS_Store"]) for _, d, f in os.walk(p))
        return f"{s.st_dev}:{s.st_ino}:{int(s.st_mtime)}@{self.t0}@{n}"

    def req(self, *paths):
        return [x for p in paths for x in (p, self.fid(p))]

    def why(self, records):
        return {r[1]: r[4] for r in records if r[0] == "result"}

    def scanned(self):
        time.sleep(1.1)
        self.t0 = int(time.time())
        time.sleep(1.1)

    def test_folder_to_trash(self):
        a = self.h("DEV/LLM/Com fyUI 'ü' [x]")
        self.write(a + "/models/sd.safetensors")
        self.write(a + "/.venv/bin/python")
        precious = self.write(self.h("Documents/bild.png"))
        os.symlink(precious, a + "/link.png")
        n = self.write(self.h("DEV/LLM/neighbour/f"))
        self.write(self.h(".Trash", os.path.basename(a), "older"))
        self.scanned()
        self.write(a + "/models/.DS_Store", b"finder")  # looking at it in Finder is no change
        before, r = self.tree(), self.req(a)
        self.assertEqual(self.results(self.run_engine("trash-found", "preview", r)), {a: "would"})
        self.assertEqual(self.tree(), before)
        self.assertEqual(self.results(self.run_engine("trash-found", "live", r)), {a: "removed"})
        self.assertFalse(os.path.exists(a))
        self.assertTrue(os.path.exists(precious) and os.path.exists(n))
        kept = [d for d, _, f in os.walk(self.h(".Trash")) if "sd.safetensors" in f]
        self.assertEqual(len(kept), 1, "everything must still be in the Trash")
        self.assertTrue(os.path.exists(self.h(".Trash", os.path.basename(a), "older")))

    def test_changed_after_search(self):
        a, b, c, d, e = (self.h("DEV", x) for x in ("new", "edited", "movedin", "swapped", "samename"))
        for p in (a, b, c, d, e):
            self.write(p + "/sub/f")
        other = self.write(self.h("other/letter.txt"))
        self.scanned()
        r = self.req(a, b, c, d, e)
        self.write(a + "/sub/later")
        with open(b + "/sub/f", "ab") as f:
            f.write(b"x")
        os.rename(os.path.dirname(other), c + "/sub/other")
        os.rename(d, d + "2")
        self.write(d + "/sub/f")
        self.write(e + "/sub/.DS_Store")
        self.write(e + "/sub/deeper/new")
        for mode in ("preview", "live"):
            got = self.why(self.run_engine("trash-found", mode, r))
            self.assertEqual({p: w[:8] for p, w in got.items()}, dict.fromkeys((a, b, c, d, e), "Hat sich"))
        self.assertTrue(all(os.path.exists(p + "/sub") for p in (a, b, c, d, e)))

    def test_in_use(self):
        a, b, c = self.h("DEV/spä 🫩 ß"), self.h("DEV/cwd"), self.h("DEV/spä")
        f = self.write(a + "/model.part")
        self.write(b + "/sub/f")
        self.write(c + "/f")
        self.scanned()
        r = self.req(a, b, c)
        with open(f) as h, subprocess.Popen(["/bin/sleep", "120"], cwd=b + "/sub") as p, subprocess.Popen(["/usr/bin/tail", "-f", f], stdout=subprocess.DEVNULL) as t:
            try:
                got = self.run_engine("trash-found", "live", r)
            finally:
                p.kill()
                t.kill()
        self.assertEqual(self.results(got), {a: "skipped", b: "skipped", c: "removed"})
        self.assertIn("benutzt", self.why(got)[a])
        self.assertIn("sleep", self.why(got)[b])
        self.assertTrue(os.path.exists(f))

    def test_refuses(self):
        """Folders no name search may ever move, whatever the request says."""
        L = "Library/"
        bad = [self.h(x) for x in ("Documents", "Downloads", "Library", L + "Caches", L + "Application Support", L + "Containers", ".Trash", ".ssh", ".config", ".cache",
                                   L + "Caches/com.apple.Safari", L + "Containers/com.apple.mail", L + "Mail/V10", L + "Messages/x", L + "Keychains/k", L + "Mobile Documents/x",
                                   L + "CloudStorage/Dropbox", "Pictures/P.photoslibrary", L + "Application Support/MobileSync", L + "Application Support/MobileSync/Backup", L + "Application Support/AddressBook",
                                   L + "Application Support/CallHistoryDB", L + "HomeKit/x", L + "Reminders/x", L + "Preferences/ByHost", L + "Application Support/1Password", ".codex", ".gemini",
                                   "Pictures/P.photoslibrary/database", "Applications/A.app/Contents", ".Trash/old", ".ssh/keys")]
        out = os.path.join(self.box, "outside")
        for p in bad + [out]:
            self.write(p + "/f")
        target = self.h("DEV/real")
        self.write(target + "/f")
        link = self.h("DEV/link")
        os.symlink(target, link)
        escape = self.h("DEV/escape")
        os.symlink(self.box, escape)
        self.scanned()
        extra = [out, self.home, link, escape + "/outside", self.h("DEV/../Documents"), self.h("documents"), self.h("DEV/none")]
        r = self.req(*bad, *extra[:-1]) + [extra[-1], "1:2:3@4@1"]
        r += [target, self.fid(target).split("@")[0]]  # no search time
        before = self.tree()
        for mode in ("preview", "live"):
            got = self.run_engine("trash-found", mode, r)
            self.assertEqual(self.results(got), dict.fromkeys(bad + extra + [target], "skipped"))
            self.assertFalse([p for p, w in self.why(got).items() if w.startswith("Hat sich") and p != target], "refused by accident")
        self.assertEqual(self.tree(), before)
        self.assertTrue(os.path.exists(out + "/f"))

    def test_contents_decide(self):
        """What lies inside counts, not only the name of the picked folder."""
        lib, mv, lock = self.h("Pictures/ComfyUI"), self.h("DEV/movedin"), self.h("DEV/locked")
        self.write(lib + "/Sub/Mein.photoslibrary/db")
        self.write(mv + "/f")
        self.write(self.h("Documents/Briefe/brief.txt"))
        self.write(lock + "/zu/f")
        os.chmod(lock + "/zu", 0)
        free = [self.h(x) for x in ("DEV/network-tool", "DEV/Cursor", "DEV/balloon-game", "Library/Application Support/Ollama", "Library/Containers/com.divamgupta.diffusionbee")]
        for p in free:
            self.write(p + "/f")
        self.scanned()
        r = self.req(lib, mv, lock, *free)
        os.rename(self.h("Documents/Briefe"), mv + "/Briefe")
        self.write(mv + "/Briefe/.DS_Store")
        self.write(mv + "/.DS_Store")
        got = self.run_engine("trash-found", "live", r)
        os.chmod(lock + "/zu", 0o755)
        self.assertEqual(self.results(got), {lib: "skipped", mv: "skipped", lock: "skipped", **dict.fromkeys(free, "removed")})
        w = self.why(got)
        self.assertTrue(w[lib].startswith("Enthält eine Fotos") and w[mv].startswith("Hat sich") and w[lock].startswith("Teile davon"), w)

    def test_own_whitelist_wins(self):
        a, b = self.h("DEV/keep"), self.h(".ollama")
        self.write(a + "/sub/f")
        self.write(b + "/models/m")
        self.scanned()
        r = self.req(a, b)
        self.assertEqual(self.results(self.run_engine("trash-found", "preview", r)), {a: "would", b: "would"})
        self.write(self.h(".config/mole/whitelist"), (a + "/sub\n").encode())
        self.assertEqual(self.results(self.run_engine("trash-found", "live", r)), {a: "skipped", b: "removed"})

    def test_never_itself(self):
        """The folder that holds the engine is outside this home, so ask the gate by copy."""
        root = self.h("DEV/purge")
        repo = os.path.join(HERE, "..", "..", "..")
        for d in ("bin", "lib"):
            shutil.copytree(os.path.join(repo, d), os.path.join(root, d))
        shutil.copy(os.path.join(repo, "mole"), root)
        shutil.copytree(os.path.join(HERE, ".."), root + "/app/engine", ignore=shutil.ignore_patterns("tests"))
        self.scanned()
        global ENGINE
        was, ENGINE = ENGINE, root + "/app/engine/purge-engine.sh"
        try:
            got = self.why(self.run_engine("trash-found", "live", self.req(self.h("DEV"), root)))
            self.assertEqual(set(got.values()), {"Darin liegt Purge selbst"})
        finally:
            ENGINE = was
        self.assertTrue(os.path.exists(root + "/lib"))


class Apps(Box):
    ID = "org.purgefixture.qz7"

    def app(self, name="PurgeFixtureQZ7", bid=None):
        p = self.h("Applications", name + ".app")
        self.write(os.path.join(p, "Contents/Info.plist"), plistlib.dumps({"CFBundleIdentifier": bid or self.ID, "CFBundleName": name, "CFBundleExecutable": name, "CFBundlePackageType": "APPL"}))
        self.write(os.path.join(p, "Contents/MacOS", name), b"#!/bin/bash\n")
        os.chmod(os.path.join(p, "Contents/MacOS", name), 0o755)
        return p

    def test_uninstall(self):
        app, other = self.app(), self.app("PurgeFixtureOther", "org.purgefixture.other")
        cache = os.path.dirname(self.write(self.h("Library/Caches", self.ID, "c")))
        data = os.path.dirname(self.write(self.h("Library/Application Support", self.ID, "docs")))
        apps = {r[1] for r in self.run_engine("list-apps") if r[0] == "app"}
        self.assertTrue({app, other} <= apps)
        before = self.tree()
        plan = self.run_engine("plan-uninstall", fields=[app])
        head = [r for r in plan if r[0] == "plan"]
        self.assertEqual(len(head), 1)
        self.assertEqual((head[0][1], head[0][3], head[0][4]), (app, "0", ""))
        kinds = {r[3]: r[2] for r in plan if r[0] == "entry"}
        self.assertEqual((kinds[app], kinds[cache], kinds[data]), ("app", "leftover", "personal"))
        ident = head[0][5]
        ids = {r[3]: r[5] for r in plan if r[0] == "entry"}
        # personal data is smuggled into the request: it must still stay
        req = ["app", app, ident, "entry", app, ids[app], "entry", cache, ids[cache], "entry", data, ids[data]]
        got = self.results(self.run_engine("uninstall", "preview", req))
        self.assertEqual((got[app], got[cache], got[data]), ("would", "would", "skipped"))
        self.assertEqual(self.tree(), before)
        got = self.results(self.run_engine("uninstall", "live", ["app", app, "1:1:1|1:1:1", "entry", app, ids[app]]))
        self.assertEqual(got, {app: "skipped"})
        self.assertTrue(os.path.exists(app))
        got = self.results(self.run_engine("uninstall", "live", req))
        self.assertEqual((got[app], got[cache], got[data]), ("removed", "removed", "skipped"))
        self.assertFalse(os.path.exists(app) or os.path.exists(cache))
        self.assertTrue(os.path.exists(data) and os.path.exists(other))
        self.assertEqual(len(os.listdir(self.h(".Trash"))), 2)

    def planned(self, app):
        plan = self.run_engine("plan-uninstall", fields=[app])
        req = ["app", app, [r for r in plan if r[0] == "plan"][0][5]]
        for r in plan:
            if r[0] == "entry" and r[2] in ("app", "leftover"):
                req += ["entry", r[3], r[5]]
        return req

    def test_replaced_leftover_and_foreign_helper(self):
        app = self.app()
        self.write(app + "/Contents/Library/LoginItems/H.app/Contents/Info.plist", plistlib.dumps({"CFBundleIdentifier": "org.other.helper"}))
        cache = os.path.dirname(self.write(self.h("Library/Caches", self.ID, "c")))
        req = self.planned(app)
        self.assertIn(cache, req)
        shutil.move(cache, self.h("Documents/old"))
        self.write(cache + "/new")
        got = self.results(self.run_engine("uninstall", "live", req))
        self.assertEqual((got[app], got[cache]), ("removed", "skipped"))
        self.assertTrue(os.path.exists(cache + "/new"))
        log = open(self.stublog).read() if os.path.exists(self.stublog) else ""
        self.assertNotIn("bootout", log)

    def test_cancel_stops_and_reports(self):
        app = self.app()
        for d in ("Caches", "Logs", "HTTPStorages", "WebKit"):
            self.write(self.h("Library", d, self.ID, "c"))
        req = self.planned(app)
        p = self.start("uninstall", "live", req)
        while p.poll() is None and not os.listdir(self.h(".Trash")):
            time.sleep(0.01)
        p.send_signal(signal.SIGTERM)
        out, _ = p.communicate(timeout=60)
        got, n = self.results(decode(out)), len(os.listdir(self.h(".Trash")))
        self.assertEqual(sum(v == "removed" for v in got.values()), n, got)
        self.assertEqual(got[app], "removed")
        self.assertNotIn(["end", "ok"], decode(out))

    def test_unticked_leftover_stays(self):
        app = self.app()
        cache = os.path.dirname(self.write(self.h("Library/Caches", self.ID, "c")))
        ident = [r for r in self.run_engine("plan-uninstall", fields=[app]) if r[0] == "plan"][0][5]
        got = self.results(self.run_engine("uninstall", "live", ["app", app, ident, "entry", app, "x"]))
        self.assertEqual(got, {app: "removed"})
        self.assertTrue(os.path.exists(cache))


if __name__ == "__main__":
    unittest.main(verbosity=2)
