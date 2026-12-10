import importlib
import io
import os
import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch
from urllib.parse import urlencode
from xml.etree import ElementTree


SERVICE_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SERVICE_DIR))
os.environ.setdefault("DATABASE_URL", "postgresql://unused:unused@127.0.0.1/unused")

linux_modules = {name: MagicMock() for name in ("grp", "pwd")} if os.name == "nt" else {}
with patch.dict(sys.modules, linux_modules), patch("psycopg2.pool.ThreadedConnectionPool"):
    route_server = importlib.import_module("route_server")


class RouteXmlSecurityTests(unittest.TestCase):
    def test_outbound_bridge_uses_configured_kamailio_endpoint(self):
        with patch.dict(os.environ, {"KAMAILIO_HOST": "10.10.0.120:5070"}):
            self.assertEqual(route_server.resolve_outbound_bridge_endpoint(), "10.10.0.120:5070")

    def test_outbound_bridge_rejects_missing_or_invalid_endpoint(self):
        for endpoint in ("", "10.10.0.120", "10.10.0.120:0", "10.10.0.120:99999", "10.10.0.120:5070;bad"):
            with self.subTest(endpoint=endpoint), patch.dict(os.environ, {"KAMAILIO_HOST": endpoint}):
                with self.assertRaises(ValueError):
                    route_server.resolve_outbound_bridge_endpoint()

    def test_default_outbound_xml_bridges_through_configured_kamailio(self):
        pool = MagicMock()
        cursor = pool.getconn.return_value.cursor.return_value.__enter__.return_value
        cursor.fetchone.side_effect = [None, (
            "tenant-a", "carrier-a", "endpoint-a", "198.51.100.10", 5060,
            "UDP", "provider", None, "PASSTHROUGH", None, None, False,
        )]
        with patch.dict(os.environ, {"KAMAILIO_HOST": "10.10.0.120:5070"}), \
             patch.object(route_server, "DB_POOL", pool), \
             patch.object(route_server.ROUTE_CACHE, "get", return_value=route_server._CACHE_MISS), \
             patch.object(route_server.ROUTE_CACHE, "set"):
            result = route_server.find_outbound_xml("tenant-a", "6477481444")
        self.assertIn("sofia/internal/6477481444@10.10.0.120:5070", result["xml_content"])
        self.assertIn("sip:6477481444@198.51.100.10:5060", result["xml_content"])
        self.assertNotIn("10.30.0.61", result["xml_content"])

    def test_ip_authenticated_identity_ignores_caller_controlled_from_user(self):
        source = {"customer_id": "tenant-a", "profile_id": None}
        with patch.object(route_server, "customer_source_identity", return_value=source), \
             patch.object(route_server, "sip_user_identity") as sip_lookup:
            self.assertEqual(
                route_server.outbound_customer_identity("203.0.113.10", 5060, None),
                source,
            )
            sip_lookup.assert_not_called()

    def test_conflicting_authenticated_sip_user_is_rejected(self):
        with patch.object(route_server, "customer_source_identity", return_value={"customer_id": "tenant-a"}), \
             patch.object(route_server, "sip_user_identity", return_value={"customer_id": "tenant-b"}):
            with self.assertRaises(LookupError):
                route_server.outbound_customer_identity("203.0.113.10", 5060, "user-b")

    def test_cli_candidates_match_nanp_did_without_country_prefix(self):
        self.assertIn(
            "4372905077", route_server.outbound_cli_candidates("+14372905077")
        )
        self.assertEqual(route_server.outbound_cli_candidates("anonymous"), ())

    def test_override_checks_presented_cli_not_internal_extension(self):
        self.assertEqual(
            route_server.effective_outbound_cli(
                {"caller_id_mode": "OVERRIDE", "caller_id_number": "4372905077"},
                "1001", "6477481444",
            ),
            "4372905077",
        )
        self.assertEqual(
            route_server.effective_outbound_cli(
                {"caller_id_mode": "STRIP_ADD", "caller_id_strip_prefix": "+1",
                 "caller_id_add_prefix": ""},
                "+14372905077", "6477481444",
            ),
            "4372905077",
        )

    def test_customer_cli_lookup_requires_active_assignment_for_same_customer(self):
        pool = MagicMock()
        connection = pool.getconn.return_value
        cursor = connection.cursor.return_value.__enter__.return_value
        cursor.fetchone.return_value = (1,)
        self.assertTrue(route_server.customer_owns_outbound_cli(
            pool, "tenant-a", "+14372905077"
        ))
        query, params = cursor.execute.call_args.args
        self.assertIn("number.customer_id = %s", query)
        self.assertIn("number.status = 'ACTIVE'", query)
        self.assertIn("inventory.status = 'ASSIGNED'", query)
        self.assertEqual(params[0], "tenant-a")
        self.assertIn("4372905077", params[1])
        pool.putconn.assert_called_once_with(connection)

    def test_outbound_cli_rejection_has_no_bridge_and_records_cdr(self):
        body = urlencode({
            "section": "dialplan",
            "Caller-Destination-Number": "6477481444",
            "Caller-Caller-ID-Number": "+14372905077",
            "variable_sip_h_X-Source-IP": "203.0.113.10",
            "variable_sip_h_X-Source-Port": "5060",
            "variable_sip_h_X-Call-Direction": "outbound",
            "variable_uuid": "session-test-123",
        }).encode()
        handler = route_server.RouteHandler.__new__(route_server.RouteHandler)
        handler.path = "/"
        handler.headers = {"Content-Length": str(len(body))}
        handler.rfile = io.BytesIO(body)
        handler.respond_xml = MagicMock()
        route = {
            "id": "route-a", "file_name": None, "xml_content": "<document/>",
            "carrier_id": "carrier-a", "carrier_endpoint_id": None,
            "caller_id_mode": "PASSTHROUGH",
        }
        with patch.object(route_server, "outbound_customer_identity", return_value={"customer_id": "tenant-a", "profile_id": None}), \
             patch.object(route_server, "find_outbound_xml", return_value=route), \
             patch.object(route_server, "customer_owns_outbound_cli", return_value=False), \
             patch.object(route_server, "record_admission_rejection") as record, \
             patch.object(route_server, "read_xml", return_value="<document/>"), \
             patch.object(route_server, "inject_billing_carrier", return_value="<document/>"), \
             patch.object(route_server, "admit") as admission:
            handler.do_POST()
        xml = handler.respond_xml.call_args.args[0]
        self.assertIn("CALLER_ID_NOT_ASSIGNED", xml)
        self.assertIn("proto_specific_hangup_cause=sip:403", xml)
        self.assertNotIn('application="bridge"', xml)
        self.assertEqual(record.call_args.kwargs["customer_id"], "tenant-a")
        admission.assert_not_called()

    def test_action_escapes_attribute_breakout(self):
        hostile = 'effective_caller_id_number=x"/><action application="hangup" data="x'
        action = route_server.xml_action("set", hostile)
        root = ElementTree.fromstring(action)

        self.assertEqual(root.tag, "action")
        self.assertEqual(root.attrib["application"], "set")
        self.assertEqual(root.attrib["data"], hostile)
        self.assertEqual(list(root), [])

    def test_outbound_number_policy_rejects_xml_and_sip_metacharacters(self):
        self.assertIsNotNone(
            route_server.DIALABLE_NUMBER_PATTERN.fullmatch("+14155550123")
        )
        self.assertIsNone(
            route_server.DIALABLE_NUMBER_PATTERN.fullmatch(
                '1415"/><action application="hangup"/>'
            )
        )

    def test_insufficient_balance_returns_valid_dialplan_with_reason(self):
        xml = route_server.build_billing_denied_xml(
            "CALL_REJECTED", "INSUFFICIENT_BALANCE", "482692", "INBOUND",
            "session-123", "number-1", "carrier-1",
        )
        root = ElementTree.fromstring(xml)
        actions = [action.attrib["data"] for action in root.findall(".//action")]
        self.assertIn("billing_rejection_reason=INSUFFICIENT_BALANCE", actions)
        self.assertIn("billing_customer_id=482692", actions)
        self.assertIn("proto_specific_hangup_cause=sip:402", actions)
        self.assertEqual(actions[-1], "CALL_REJECTED")

    def test_rejected_call_is_recorded_without_b_leg(self):
        pool = MagicMock()
        connection = pool.getconn.return_value
        cursor = connection.cursor.return_value.__enter__.return_value
        route_server.record_admission_rejection(
            pool, session_id="session-123", customer_id="482692",
            direction="INBOUND", reason="INSUFFICIENT_BALANCE",
            source_ip="51.79.127.122", source_port=5060,
            caller_number="2154697019", destination_number="8000777777",
            route_id="route-1", number_id="number-1", carrier_id="carrier-1",
        )
        query, params = cursor.execute.call_args.args
        self.assertIn("ON CONFLICT (session_uuid) DO NOTHING", query)
        self.assertIn("'RATED'", query)
        self.assertEqual(params[-2:], ("INSUFFICIENT_BALANCE", "CALL_REJECTED"))
        pool.putconn.assert_called_once_with(connection)


if __name__ == "__main__":
    unittest.main()
