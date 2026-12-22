#!/usr/bin/env python3
"""Serves a directory on localhost. Usage: serve.py <dir> <port>

http.server's own command looks its host name up before it listens, which can hang on DNS.
"""
import functools
import http.server
import socketserver
import sys


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
Server(("127.0.0.1", int(sys.argv[2])), handler).serve_forever()
