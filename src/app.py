#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""上号器 2.0 (Mac) — 用 ego lite 多 profile 隔离管理多个 Muse 号。"""
import os, sys, time, threading, queue, tkinter as tk
from tkinter import ttk, messagebox

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import store, ego_bridge

APP_TITLE = "上号器 2.0 · Mac"
MUSE_URL = "https://muse.ai/"


class App:
    def __init__(self, root):
        self.root = root
        root.title(APP_TITLE)
        root.geometry("880x600")
        root.minsize(760, 520)
        self.accs = store.load_accounts()
        self.cfg = store.load_config()
        self.q = queue.Queue()
        self.busy = False
        self._build()
        self._refresh_list()
        self._status("就绪 · 账号 %d 个 · 保活=%s" % (len(self.accs), self.cfg.get("KeepAlive", 3)))
        self.root.after(120, self._poll)

    # ---------- UI ----------
    def _build(self):
        top = ttk.Frame(self.root, padding=(10, 8))
        top.pack(fill="x")
        ttk.Label(top, text="保活:").pack(side="left")
        self.ka = tk.StringVar(value=str(self.cfg.get("KeepAlive", 3)))
        cb = ttk.Combobox(top, textvariable=self.ka, values=["0", "1", "3"], width=5, state="readonly")
        cb.pack(side="left", padx=4)
        cb.bind("<<ComboboxSelected>>", lambda e: self._on_ka())
        ttk.Label(top, text="0=全部常开  1=只留当前  3=最近3个").pack(side="left", padx=6)
        ttk.Button(top, text="关闭全部窗口", command=self._close_all).pack(side="right")

        mid = ttk.Frame(self.root, padding=(10, 4))
        mid.pack(fill="both", expand=True)
        cols = ("email", "type", "profile", "used")
        self.tree = ttk.Treeview(mid, columns=cols, show="headings", height=14)
        for col, txt, w in [("email", "邮箱", 300), ("type", "类型", 90),
                            ("profile", "Profile", 110), ("used", "最近使用", 150)]:
            self.tree.heading(col, text=txt)
            self.tree.column(col, width=w, anchor="w")
        self.tree.pack(side="left", fill="both", expand=True)
        sb = ttk.Scrollbar(mid, orient="vertical", command=self.tree.yview)
        sb.pack(side="right", fill="y")
        self.tree.configure(yscrollcommand=sb.set)

        ops = ttk.Frame(self.root, padding=(10, 4))
        ops.pack(fill="x")
        ttk.Button(ops, text="开浏览器上号", command=self._open_selected).pack(side="left", padx=2, pady=4)
        ttk.Button(ops, text="删除账号", command=self._delete_selected).pack(side="left", padx=2)
        ttk.Button(ops, text="同步 Profile", command=self._sync_profiles).pack(side="left", padx=2)
        ttk.Button(ops, text="重新载入", command=self._reload).pack(side="left", padx=2)

        imp = ttk.LabelFrame(self.root, text="导入账号（每行一个）", padding=8)
        imp.pack(fill="x", padx=10, pady=6)
        self.import_text = tk.Text(imp, height=5, wrap="none")
        self.import_text.pack(fill="x")
        ttk.Label(imp, text="格式: 邮箱----取码链接 ｜ 邮箱----密码----client_id----refresh_token ｜ 邮箱----cookie文件路径").pack(anchor="w", pady=2)
        ttk.Button(imp, text="导入", command=self._do_import).pack(anchor="e", pady=2)

        self.status = ttk.Label(self.root, text="", relief="sunken", anchor="w", padding=(6, 3))
        self.status.pack(fill="x", side="bottom")

    def _status(self, s):
        self.status.config(text=s)

    def _refresh_list(self):
        for i in self.tree.get_children():
            self.tree.delete(i)
        for a in self.accs:
            u = a.get("lastUsed", 0)
            us = time.strftime("%m-%d %H:%M", time.localtime(u)) if u else "-"
            self.tree.insert("", "end", values=(a["email"], a.get("type", ""),
                                                a.get("profileId") or "-", us))

    def _selected_email(self):
        sel = self.tree.selection()
        if not sel:
            return None
        return self.tree.item(sel[0], "values")[0]

    # ---------- 后台任务 ----------
    def _bg(self, fn, done):
        if self.busy:
            messagebox.showinfo("提示", "有操作正在进行，请稍候")
            return
        self.busy = True
        self._status("处理中…")

        def worker():
            try:
                res = fn()
            except Exception as e:
                res = {"ok": False, "error": str(e)}
            self.q.put((done, res))

        threading.Thread(target=worker, daemon=True).start()

    def _poll(self):
        try:
            done, res = self.q.get_nowait()
        except queue.Empty:
            pass
        else:
            self.busy = False
            done(res)
        self.root.after(120, self._poll)

    # ---------- 操作 ----------
    def _on_ka(self):
        self.cfg["KeepAlive"] = int(self.ka.get())
        store.save_config(self.cfg)
        self._status("保活已设为 %s，下次上号生效" % self.ka.get())
        # 立即按新规则淘汰
        self._evict()

    def _do_import(self):
        lines = [l.strip() for l in self.import_text.get("1.0", "end").splitlines() if l.strip()]
        added = 0
        for line in lines:
            a = store.parse_account_line(line)
            if not a:
                continue
            if any(x["email"] == a["email"] for x in self.accs):
                continue
            a["profileId"] = ""
            a["lastUsed"] = 0
            self.accs.append(a)
            added += 1
        store.save_accounts(self.accs)
        self.import_text.delete("1.0", "end")
        self._refresh_list()
        messagebox.showinfo("导入", "新增 %d 个账号（重复邮箱已跳过）" % added)

    def _sync_profiles(self):
        def work():
            r = ego_bridge.list_profiles()
            if r.get("ok"):
                m = {p["name"]: p["id"] for p in r["profiles"]}
                for a in self.accs:
                    if a["email"] in m:
                        a["profileId"] = m[a["email"]]
                store.save_accounts(self.accs)
            return r
        def done(r):
            self._refresh_list()
            self._status("已同步 %d 个 ego profile" % len(r.get("profiles", [])) if r.get("ok")
                         else "同步失败: %s" % r.get("error", ""))
        self._bg(work, done)

    def _reload(self):
        self.accs = store.load_accounts()
        self.cfg = store.load_config()
        self.ka.set(str(self.cfg.get("KeepAlive", 3)))
        self._refresh_list()
        self._status("已重新载入")

    def _open_selected(self):
        email = self._selected_email()
        if not email:
            messagebox.showwarning("提示", "请先选中一个账号")
            return
        acc = next((a for a in self.accs if a["email"] == email), None)
        if not acc:
            return
        self._status("正在上号: %s" % email)

        def work():
            # 1. 确保独立 profile
            pr = ego_bridge.ensure_profile(email)
            if not pr.get("ok"):
                return pr
            pid = pr["profile"]["id"]
            acc["profileId"] = pid
            # 2. 准备 cookie / 取码链接
            cookies, link = None, None
            if acc["type"] == "cookie":
                try:
                    cookies = store.parse_cookie_file(acc["secret"])
                except Exception as e:
                    return {"ok": False, "error": "读取 cookie 失败: %s" % e}
            elif acc["type"] == "link":
                link = acc["secret"]
            elif acc["type"] == "oauth":
                link = MUSE_URL  # oauth 号先打开主页，token 逻辑按需扩展
            # 3. 上号，保活模式下让 space 跨进程留存
            keep = self.cfg.get("KeepAlive", 3) != 1
            r = ego_bridge.open_account(store.space_name(email), pid,
                                        cookies=cookies, link=link, keep=keep)
            if r.get("ok"):
                acc["lastUsed"] = int(time.time())
                store.save_accounts(self.accs)
            return r

        def done(r):
            if r.get("ok"):
                self._refresh_list()
                self._status("上号完成: %s · 登录检测=%s" % (email, r.get("loginOk")))
                self._evict()
            else:
                self._status("上号失败: %s" % r.get("error", ""))
                messagebox.showerror("错误", r.get("error", "未知错误"))
        self._bg(work, done)

    def _evict(self):
        """按 KeepAlive 淘汰最久未用的 space。"""
        ka = self.cfg.get("KeepAlive", 3)
        if ka == 0:
            return
        active = [a for a in self.accs if a.get("lastUsed", 0) and a.get("profileId")]
        active.sort(key=lambda a: a["lastUsed"], reverse=True)
        for victim in active[ka:]:
            ego_bridge.close_space(store.space_name(victim["email"]))
            victim["lastUsed"] = 0
            store.save_accounts(self.accs)

    def _delete_selected(self):
        email = self._selected_email()
        if not email:
            return
        if not messagebox.askyesno("删除", "确定删除账号 %s？" % email):
            return
        ego_bridge.close_space(store.space_name(email))
        self.accs = [a for a in self.accs if a["email"] != email]
        store.save_accounts(self.accs)
        self._refresh_list()
        self._status("已删除 %s" % email)

    def _close_all(self):
        def work():
            for a in self.accs:
                if a.get("profileId"):
                    ego_bridge.close_space(store.space_name(a["email"]))
                    a["lastUsed"] = 0
            store.save_accounts(self.accs)
            return {"ok": True}
        self._bg(work, lambda r: self._status("已关闭全部窗口"))


def main():
    root = tk.Tk()
    App(root)
    root.mainloop()


if __name__ == "__main__":
    main()
