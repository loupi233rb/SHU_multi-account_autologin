#!/usr/bin/env python3
# -*- coding: utf-8 -*-

import subprocess
import time
import re
from urllib.parse import urlparse
import os
import tempfile

with open("login.log", "w", encoding="utf-8") as f:
    f.write("=== autologin.py log ===\n")

COOKIE_DIR = os.path.join(tempfile.gettempdir(), "campus_cookies")
os.makedirs(COOKIE_DIR, exist_ok=True)

def cookie_file_for_iface(iface):
    # 每个接口一个 cookie 文件，避免串线
    return os.path.join(COOKIE_DIR, f"{iface}.cookie")

userId = "****"
password = "******"

IFACES = [
    "***",
    "***",
    "***",
    "***"
]

CHECK_URL = "http://www.google.cn/generate_204"

PORTAL_DISCOVER_URL = "http://123.123.123.123"

LOGIN_URL = "http://10.10.9.9/eportal/InterFace.do?method=login"

# ifup 后等待拿到 IP 的最长秒数
WAIT_IP_TIMEOUT = 20

# IP 轮询间隔
WAIT_IP_INTERVAL = 0.5

def run_cmd(cmd, shell=False):
    """执行命令并返回 (returncode, stdout, stderr)"""
    p = subprocess.run(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="ignore",
        shell=shell
    )
    # use returncode rather than stderr
    if p.returncode != 0:
        print("\ncmd ERROR: \n"+p.stderr+"\n")
    return p.returncode, p.stdout, p.stderr


def check_internet_by_iface(iface):
    cmd = f"mwan3 use {iface} curl -sS -L -m 5 --max-redirs 3 http://www.msftconnecttest.com/connecttest.txt"
    result = subprocess.run(cmd,shell=True,
                            capture_output=True, text=True)
    if result.returncode == 0 and "Microsoft Connect Test" in result.stdout:
        return True
    else:
        return False


def ifdown_iface(downup_iface):
    cmd = ["ifdown", downup_iface]
    return run_cmd(cmd)


def ifup_iface(downup_iface):
    cmd = ["ifup", downup_iface]
    return run_cmd(cmd)

def discover_portal_info(iface):
    cookie_file = cookie_file_for_iface(iface)
    cmd = [
        "mwan3","use",iface,
        "curl",
        "-sS",
        "--max-time", "8",
        "-c", cookie_file,   # 保存服务端 set-cookie（含 JSESSIONID）
        "-b", cookie_file,   # 如果之前已有 cookie，顺便带上
        PORTAL_DISCOVER_URL
    ]
    code, body, _ = run_cmd(cmd)
    
    body = body.partition("\n")[2]

    if len(body) <= 0:
        return "","", cookie_file

    match = re.search(r"href='([^']*)'", body)
    if not match:
        return "", "", cookie_file
    redirect_url = match.group(1)
    parsed = urlparse(redirect_url)
    query_string = parsed.query
    print(query_string)
    return redirect_url, query_string, cookie_file

def encode_query_string(query_string):
    return query_string.replace("&", "%2526").replace("=", "%253D")


def login_portal(iface, query_string, redirect_url, cookie_file=None):

    post_data = f"userId={userId}&password={password}&service=shu&queryString={encode_query_string(query_string)}&operatorPwd=&operatorUserId=&validcode=&passwordEncrypt=false"

    cmd = f"mwan3 use {iface} curl -sS --max-time 10 -X POST -b {cookie_file} -c {cookie_file} {LOGIN_URL} -H 'Content-Type:application/x-www-form-urlencoded' --data '{post_data}'"

    code, out, _ = run_cmd(cmd,True)
    return out.partition("\n")[2]


def process_one(iface):
    if check_internet_by_iface(iface):
        return True, f"{iface}: already online"
    # 2) ifdown 释放
    ifdown_iface(iface)

    # 3) ifup 启动
    ifup_iface(iface)

    time.sleep(3)

    # 5) 访问 123.123.123.123，提取 redirect_url + queryString
    redirect_url, query_string, cookies = discover_portal_info(iface)
    
    if not redirect_url:
        return False, f"{iface}: cannot parse portal redirect url"

    out = login_portal(iface, query_string, redirect_url, cookies)
    with open("login.log", "a", encoding="utf-8") as f:
        f.write(f"=== {iface} login result ===\n")
        f.writelines(out)
    print(out)

    # 7) 再次检查联网
    if check_internet_by_iface(iface):
        return True, f"{iface}: login success"

    return False, f"{iface}: login posted but still offline"


def main():
    for i in range(len(IFACES)):
        iface = IFACES[i]
        ok, msg = process_one(iface)
        print(msg)


if __name__ == "__main__":
    main()
