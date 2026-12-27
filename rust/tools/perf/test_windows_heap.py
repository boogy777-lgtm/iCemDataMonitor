"""Fail-closed checks for external ETW evidence validation; no Windows dependency."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, call, patch
from windows_heap import (TraceLoss, existing_profile_loggers, heap_totals, loss_counters,
                          profile, remove_owned_executable, xperf_lost_events)


class LoggerInventoryEvidence(unittest.TestCase):
    def test_actual_defender_lowpriv_name_is_not_wpr(self):
        self.assertEqual(existing_profile_loggers(
            'Logger Name           : DefenderApiLoggerLowPriv\n'
            'Events Lost           : 2\nLogger Name : RTEvents\n'), [])

    def test_existing_profile_sessions_still_rejected(self):
        self.assertEqual(existing_profile_loggers(
            'Logger Name : WPR_initiated_Heap\nLogger Name : HeapSession\n'),
            ['WPR_initiated_Heap', 'HeapSession'])

    def test_unknown_inventory_fails_closed(self):
        for text in ('', 'No known logger fields', 'Logger Name :\n',
                     'Logger Name :\nEvents Lost : 0\n'):
            with self.assertRaises(RuntimeError):
                existing_profile_loggers(text)


class CleanupEvidence(unittest.TestCase):
    def test_locked_executable_preserves_summary_error_path(self):
        exe = Mock()
        exe.unlink.side_effect = PermissionError('file remains locked')
        errors = []
        remove_owned_executable(exe, errors)
        self.assertEqual(len(errors), 1)
        self.assertIn('file remains locked', errors[0])
        exe.unlink.assert_called_once_with(missing_ok=True)


class TraceLossEvidence(unittest.TestCase):
    def test_actual_dumper_trace_header(self):
        raw = (Path(__file__).parent / 'fixtures/run40192653339-dumper-excerpt.csv').read_text()
        self.assertEqual(loss_counters(raw), {'events lost': [0], 'buffers lost': [0]})
        with self.assertRaisesRegex(TraceLoss, 'lost events'):
            loss_counters(raw.replace('Events Lost: 0', 'Events Lost: 1'))
        with self.assertRaisesRegex(RuntimeError, 'unknown ETW loss'):
            loss_counters(raw.replace('Buffers lost: 0', 'Buffers lost: unknown'))

    def test_zero_actual_counters(self):
        self.assertEqual(loss_counters('Events Lost: 0\nLog Buffers Lost: 0\n'),
                         {'events lost': [0], 'log buffers lost': [0]})

    def test_any_session_loss_rejected(self):
        with self.assertRaisesRegex(RuntimeError, 'lost events'):
            loss_counters('Events Lost: 0\nEvents Lost: 12\nLog Buffers Lost: 0\n')

    def test_unknown_or_incomplete_evidence_rejected(self):
        for raw in ('', 'Events Lost: 0', 'Events Lost: unknown\nBuffers Lost: 0',
                    'All events fine\nBuffers Lost: 0'):
            with self.subTest(raw=raw), self.assertRaises(RuntimeError) as caught:
                loss_counters(raw)
            self.assertNotIsInstance(caught.exception, TraceLoss)

    def test_only_the_known_xperf_loss_diagnostic_is_recoverable(self):
        evidence = Path(__file__).resolve().parents[2] / 'docs/evidence/nplus1-r4-run40250966619-attempt1.json'
        raw = json.loads(evidence.read_text(encoding='utf-8'))['process_lifetime_heap']
        code = raw['xperf_exit']
        output = raw['error'].split(f'exited {code}: ', 1)[1]
        self.assertTrue(xperf_lost_events(code, output))
        self.assertFalse(xperf_lost_events(1, output))
        for bad in (output.replace('4943', '0'), output + 'disk failed', '', 'access denied'):
            self.assertFalse(xperf_lost_events(code, bad))


class RetryEvidence(unittest.TestCase):
    lost = dict(status='OPEN', error='lost trace', trace_loss=True, cleanup_errors=[])
    ok = dict(status='RECORDED_RAW_HEAP_TOTALS', cleanup_errors=[])

    def setUp(self):
        # A simulated trace loss must not emit a real Actions workflow warning.
        self.enterContext(patch('windows_heap.print', create=True))
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.output = Path(temp.name) / 'heap'
        self.retry = Path(temp.name) / 'heap-retry'

    def test_clean_retry_retains_both_reports(self):
        def fake_capture(directory):
            result = self.lost if directory == self.output else self.ok
            (directory / 'heap-summary.json').write_text(json.dumps(result), encoding='utf-8')
            return result
        with patch('windows_heap.capture', side_effect=fake_capture) as capture:
            self.assertEqual(profile(self.output, allow_retry=True), 0)
            self.assertEqual(capture.call_args_list, [call(self.output), call(self.retry)])
        for directory, expected in [(self.output, self.lost), (self.retry, self.ok)]:
            self.assertEqual(json.loads((directory / 'heap-summary.json').read_text(encoding='utf-8')), expected)

    def test_skip_retry_for_unknown_failures_cleanup_failures_and_manual_runs(self):
        for index, (report, enabled, expected) in enumerate([
            (self.ok, True, 0), (self.lost, False, 1),
            (dict(self.lost, cleanup_errors=['WPR stop failed']), True, 1),
            (dict(status='OPEN', error='ETW lost events/buffers', cleanup_errors=[]), True, 1),
        ]):
            output = self.output / str(index)
            with self.subTest(report=report), patch('windows_heap.capture', return_value=report) as capture:
                self.assertEqual(profile(output, allow_retry=enabled), expected)
                capture.assert_called_once_with(output)

    def test_second_loss_or_cleanup_error_cannot_pass_or_trigger_third_attempt(self):
        for index, result in enumerate([self.lost, dict(self.ok, cleanup_errors=['locked'])]):
            with self.subTest(result=result), patch('windows_heap.capture', side_effect=[self.lost, result]) as capture:
                self.assertEqual(profile(self.output / str(index), allow_retry=True), 1)
                self.assertEqual(capture.call_count, 2)

    def test_existing_retry_evidence_is_never_overwritten(self):
        self.retry.mkdir()
        with patch('windows_heap.capture', return_value=self.lost) as capture:
            with self.assertRaises(FileExistsError):
                profile(self.output, allow_retry=True)
            capture.assert_called_once_with(self.output)


class HeapCountEvidence(unittest.TestCase):
    def test_actual_xperf_total_and_per_heap_rows_are_not_summed(self):
        raw = (Path(__file__).parent / 'fixtures/run40192653339-heap-totals.txt').read_text()
        rows = heap_totals(raw, True)
        self.assertEqual(len(rows), 4)
        self.assertEqual(rows[0]['allocation_calls'], 783)
        self.assertEqual(rows[0]['allocated_size_KB_native'], '222.7')
        self.assertEqual(rows[0]['native_row'][-1], 'TOTAL')
        self.assertEqual(rows[1]['allocation_calls'], 773)

    def test_native_table_preserves_kb_precision(self):
        rows = heap_totals('Alloc Count,Alloc Size (KB),Heap Handle\n12,2.125,0x1234\n', True)
        self.assertEqual(rows[0]['allocation_calls'], 12)
        self.assertEqual(rows[0]['allocated_size_KB_native'], '2.125')

    def test_unknown_empty_and_zero_capture_rejected(self):
        for raw in ('PID 123 no allocation events', 'Alloc Count,Alloc Size (KB)\n',
                    'Alloc Count,Alloc Size (KB)\n0,0.000\n'):
            with self.subTest(raw=raw), self.assertRaises(RuntimeError):
                heap_totals(raw, True)

    def test_whitespace_native_table(self):
        self.assertEqual(heap_totals('Alloc number  Alloc size KB  Heap handle\n17  1.5  abc')[0]
                         ['allocation_calls'], 17)


if __name__ == '__main__':
    unittest.main()
