"""Offline station evidence checks. No OPC client, device or SDK required."""
import asyncio
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

SCRIPT = Path(__file__).resolve().parents[1] / 'acceptance/station_probe.py'
SPEC = importlib.util.spec_from_file_location('station_probe', SCRIPT)
probe = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(probe)


def frame(value, generation, ticks=2, status='Good'):
    return dict(value=value, generation=generation, writer_ticks=ticks,
                writer_utc=probe.writer_utc(ticks), capture_status='captured', active=True,
                status=status)


class StationContract(unittest.TestCase):
    def test_only_active_measurement_slots(self):
        for item, zone in [('var4', 'COM'), ('var198', 'COM'), ('var200', 'LAN'),
                           ('var398', 'LAN'), ('var400', 'RAW'), ('var598', 'RAW')]:
            self.assertEqual(zone, probe.zone_for(item))
        for item in ('var0', 'var5', 'var600', 'var06', 'var8x', 'capture_generation'):
            with self.assertRaises(ValueError):
                probe.zone_for(item)

    def test_local_and_credentialed_endpoints_rejected(self):
        for url in ('opc.tcp://localhost:4840/', 'http://example:4840/', 'opc.tcp://a:b@host:4840/'):
            with self.assertRaises(ValueError):
                probe.validate_endpoint(url)
        for peer in ('127.0.0.2', '::1', '::ffff:127.0.0.1', '::ffff:192.0.2.1', '0.0.0.0'):
            with self.assertRaises(ValueError):
                probe.remote_peer(peer, '192.0.2.1')
        self.assertEqual('192.0.2.2', probe.remote_peer('192.0.2.2', '192.0.2.1'))

    def test_unrepresentable_markers_and_time_writes_rejected(self):
        for item, marker in [('var4', '1'), ('var6', 'NaN'), ('var400', 'inf'), ('var6', '1e100')]:
            with self.assertRaises(ValueError):
                probe.marker_value(item, marker)
        self.assertEqual(4.5, probe.marker_value('var200', '4.5'))

    def test_zone_clock(self):
        self.assertEqual('1970-01-01T00:00:00+00:00', probe.writer_utc(621355968000000000))
        self.assertIsNone(probe.writer_utc(0))

    def test_json_result_and_exit_status(self):
        for error, code, result in [(RuntimeError('test'), 1, 'fail'),
                                     (probe.Inconclusive('test'), 2, 'inconclusive'), (None, 0, 'pass')]:
            with tempfile.TemporaryDirectory() as root, patch.object(probe, 'probe', side_effect=error):
                output = Path(root) / 'probe.json'
                args = ['--endpoint', 'opc.tcp://192.0.2.2:4840/', '--item', 'var6', '--commit',
                        'a' * 40, '--installer-sha256', 'b' * 64, '--output', str(output)]
                self.assertEqual(code, probe.main(args))
                report = json.loads(output.read_text(encoding='utf-8'))
                self.assertEqual(result, report['result'])
                self.assertEqual('not_requested', report['write_state'])
                self.assertEqual('a' * 40, report['operator_supplied']['commit'])
                with self.assertRaises(FileExistsError):
                    probe.main(args)


class StationEvidence(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.events = asyncio.Queue()
        self.events.put_nowait(frame(1, 1, 1))
        self.events.put_nowait(frame(2, 2))
        self.write = AsyncMock()
        self.report = {}

    async def check(self, *frames, marker=None):
        read = AsyncMock(side_effect=[frame(1, 1, 1), *frames])
        await probe.verify(read, self.events, self.write, marker, .05, self.report)

    async def test_no_write_by_default(self):
        await self.check(frame(2, 2))
        self.write.assert_not_awaited()
        self.assertTrue(self.report['subscription_change_verified'])

    async def test_no_false_pass_on_stale_generation(self):
        with self.assertRaises(probe.Inconclusive):
            await self.check(frame(2, 1), marker=99.)
        self.write.assert_not_awaited()

    async def test_unchanged_writer_is_inconclusive(self):
        with self.assertRaises(probe.Inconclusive):
            await self.check(frame(2, 2, 1))

    async def test_bad_quality_prevents_write(self):
        with self.assertRaises(RuntimeError):
            await self.check(frame(2, 2, status='BadOutOfService'), marker=99.)
        self.write.assert_not_awaited()

    async def test_no_echo_no_pass(self):
        with self.assertRaises(probe.Inconclusive):
            await self.check(frame(2, 2), frame(2, 3), marker=99.)
        self.write.assert_awaited_once_with(99.)

    async def test_marker_survives_fresh_scan(self):
        with self.assertRaises(RuntimeError):
            await self.check(frame(2, 2), frame(99, 2), frame(99, 3), marker=99.)

    async def test_one_write_then_new_generation_restore(self):
        await self.check(frame(2, 2), frame(99, 2), frame(2, 2), frame(2, 3), marker=99.)
        self.assertEqual('restored_on_new_capture', self.report['write_state'])
        self.write.assert_awaited_once_with(99.)


if __name__ == '__main__':
    unittest.main()
