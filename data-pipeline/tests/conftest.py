import socket

import pytest


@pytest.fixture(autouse=True)
def no_network(monkeypatch):
    """測試不連外：下載改在背景進行後，漏掉替身也看不出來，會悄悄連到政府網站。"""
    def refuse(*args, **kwargs):
        raise OSError("測試不可連網")

    monkeypatch.setattr(socket, "create_connection", refuse)
