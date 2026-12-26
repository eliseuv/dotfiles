import json
from unittest import TestCase
from unittest.mock import Mock

from test_dashboard_hosts import definitions
from config_graph import Reports, combine


class GraphTests(TestCase):
    def test_shared_nodes_gaps_and_branches(self):
        graph = combine({
            "Here": dict(local="local", remote="tip", fetched=2,
                         subjects={"local": "work", "tip": "origin", "base": "base"},
                         parents={"local": ["base"], "tip": ["hidden"], "hidden": ["base"]},
                         tags={"base": ["other-2"]}),
            "Other": dict(local="base", remote="tip", cached=True, fetched=1,
                          generation={"number": 2, "revision": "base-dirty"},
                          tags={"base": ["other-2", "here-1"]}),
        })
        rows = graph["commits"]
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[-1]["sha"], "base")
        self.assertEqual(rows[-1]["tags"], ["here-1", "other-2"])
        self.assertEqual({c["sha"]: c["parents"] for c in rows},
                         {"local": {"base": 0}, "tip": {"base": 1}, "base": {}})
        self.assertEqual(graph["hosts"]["Other"]["running"], "base")
        self.assertTrue(graph["hosts"]["Other"]["partial"])

    def test_cache_preserves_success_and_excludes_sensitive_fields(self):
        body = dict(token="secret", files=["private"], local="a", remote="a",
                    tree={"subjects": {"a": "one"}, "graph": {"ancestry": ["a"], "extra": ["orphan"]}})
        read = Mock(side_effect=[body, ValueError()])
        reports = Reports(read)
        reports.pending.add("h")
        reports.refresh("h")
        reports.pending.add("h")
        with self.assertLogs():
            reports.refresh("h")
        graph = combine(reports.read(["h", "offline"], set()))
        self.assertEqual(graph["remote"], "a")
        self.assertEqual({c["sha"] for c in graph["commits"]}, {"a", "orphan"})
        self.assertTrue(graph["hosts"]["h"]["cached"])
        self.assertIsNone(graph["hosts"]["offline"]["local"])
        self.assertNotIn("secret", json.dumps(graph))
        self.assertNotIn("private", json.dumps(graph))

    def test_endpoint_requires_header(self):
        ns = definitions("svcctl.py")
        ns["config_graph_response"] = Mock(return_value={"commits": []})
        handler = Mock(path="/api/svc/config/")
        handler.guarded.return_value = False
        ns["Handler"].do_GET(handler)
        ns["config_graph_response"].assert_not_called()
        handler.guarded.return_value = True
        ns["Handler"].do_GET(handler)
        handler.reply.assert_called_once_with(200, {"commits": []})
