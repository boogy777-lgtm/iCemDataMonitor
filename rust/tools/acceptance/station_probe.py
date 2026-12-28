#!/usr/bin/env python3
"""Second-PC check of one iCem station variable. Read-only unless explicitly requested."""
import argparse
import asyncio
from datetime import datetime, timedelta, timezone
from importlib.metadata import version
import ipaddress
import json
import math
from pathlib import Path
import re
import socket
import struct
from urllib.parse import urlsplit


class Inconclusive(Exception):
    """The observations cannot establish the requested result."""


def zone_for(item):
    if re.fullmatch(r'var[1-9][0-9]{0,2}', item):
        address = int(item[3:])
        if 4 <= address < 600 and address % 2 == 0:
            return ('COM', 'LAN', 'RAW')[address // 200]
    raise ValueError('Choose an active measurement pair var4, var6, ..., var598')


def validate_endpoint(endpoint):
    url = urlsplit(endpoint)
    if (url.scheme != 'opc.tcp' or not url.hostname or not url.port or url.username is not None
            or url.path not in ('', '/') or url.query or url.fragment):
        raise ValueError('Expected opc.tcp://station:port/ without credentials or options')
    if url.hostname.rstrip('.').casefold() in ('localhost', socket.gethostname().casefold()):
        raise ValueError('Run this probe on a second PC')


def remote_peer(peer, local):
    def normalized(address):
        ip = ipaddress.ip_address(address.split('%')[0])
        return getattr(ip, 'ipv4_mapped', None) or ip

    ip = normalized(peer)
    if ip.is_loopback or ip.is_unspecified or ip.is_multicast or ip == normalized(local):
        raise ValueError('Local endpoints cannot prove remote access')
    return str(ip)


def marker_value(item, value):
    if item == 'var4':
        raise ValueError('Do not write to the COM timestamp')
    try:
        marker = struct.unpack('<f', struct.pack('<f', float(value)))[0]
    except (ValueError, OverflowError) as error:
        raise ValueError('Marker must be a finite Float32') from error
    if not math.isfinite(marker):
        raise ValueError('Marker must be a finite Float32')
    return marker


def utc_now():
    return datetime.now(timezone.utc).isoformat()


def writer_utc(ticks):
    if not 0 < ticks <= 3155378975999999999:
        return None
    return (datetime(1, 1, 1, tzinfo=timezone.utc) + timedelta(microseconds=ticks // 10)).isoformat()


def sample(data):
    value = data.Value.Value if data.Value is not None else None
    return dict(value=value if type(value) in (float, int) and math.isfinite(value) else None,
                status=data.StatusCode.name, received_utc=utc_now(),
                server_utc=data.ServerTimestamp.isoformat() if data.ServerTimestamp else None,
                source_utc=data.SourceTimestamp.isoformat() if data.SourceTimestamp else None)


def check_sample(observation):
    if observation['status'] != 'Good' or observation['value'] is None:
        raise RuntimeError(f"Expected Good and finite value, got {observation}")


async def verify(read, events, write, marker, seconds, report):
    async def frame(label):
        result = await read()
        report[label] = result
        check_sample(result)
        if result['capture_status'] != 'captured' or not result['active'] or result['generation'] <= 0:
            raise RuntimeError('No fresh capture of an active zone')
        return result

    first = await frame('initial_read')
    initial = report['initial_notification'] = await asyncio.wait_for(events.get(), 8)
    check_sample(initial)
    print('Subscription ready. Change the selected test signal at the source, then hold it.', flush=True)
    deadline = asyncio.get_running_loop().time() + seconds
    while True:
        try:
            event = await asyncio.wait_for(events.get(), deadline - asyncio.get_running_loop().time())
        except TimeoutError as error:
            raise Inconclusive('No matching changed notification and newer AddIn sample') from error
        report['last_notification'] = event
        check_sample(event)
        if event['value'] in (initial['value'], first['value']):
            continue
        changed = await frame('changed_read')
        if (changed['generation'] > first['generation'] and changed['value'] == event['value']
                and changed['writer_ticks'] > first['writer_ticks'] and changed['writer_utc']):
            break

    report['subscription_change_verified'] = True
    if marker is None:
        return
    if marker == changed['value']:
        raise Inconclusive('Marker equals current source value. No write sent')
    report['write_state'] = 'attempted'
    await write(marker)  # Only one request. Never retry or restore by writing a stale value.
    report['write_state'] = 'acknowledged'
    echo = await frame('write_readback')
    if echo['value'] != marker:
        raise Inconclusive('Write acknowledged but no marker observed before the next scan')
    report['write_state'] = 'observed'
    for _ in range(50):
        await asyncio.sleep(.1)
        after = await frame('post_write_read')
        if after['generation'] > echo['generation']:
            if after['value'] == changed['value']:
                report['write_state'] = 'restored_on_new_capture'
                return
            if after['value'] == marker and after['writer_ticks'] == changed['writer_ticks']:
                raise RuntimeError('Marker persisted into a newer capture')
            raise Inconclusive('Source changed during the test. Restoration is unconfirmed')
    raise Inconclusive('No newer capture observed after the write. Check the station')


async def probe(args, report):
    if version('asyncua') != '2.1.0':
        raise RuntimeError('Install asyncua 2.1.0 from windows-asyncua.requirements.txt')
    from asyncua import Client, ua

    async with Client(args.endpoint, timeout=6) as client:
        transport = client.uaclient.protocol.transport
        local = transport.get_extra_info('sockname')[0]
        report['peer'] = remote_peer(transport.get_extra_info('peername')[0], local)
        report['local'] = local
        ns = await client.get_namespace_index('urn:icem:bus:v1')
        zone = report['zone']
        names = [args.item, 'capture_generation', 'capture_status', zone + '_producer_active',
                 zone + '_writer_ticks', zone + '_write_count']
        nodes = [client.get_node(ua.NodeId(name, ns)) for name in names]
        params = ua.ReadParameters()
        params.TimestampsToReturn = ua.TimestampsToReturn.Both
        params.NodesToRead = [ua.ReadValueId(NodeId=node.nodeid, AttributeId=ua.AttributeIds.Value)
                              for node in nodes]

        async def read():
            # One batch shares a server-side snapshot guard.
            value, *meta = await client.uaclient.read(params)
            for field in meta:
                field.StatusCode.check()
            generation, status, active, ticks, count = [field.Value.Value for field in meta]
            expected = ua.VariantType.Int32 if args.item == 'var4' else ua.VariantType.Float
            if value.Value is None or value.Value.VariantType != expected:
                raise RuntimeError(f'Unexpected type or missing value: {value.StatusCode.name}')
            return dict(**sample(value), generation=generation, capture_status=status, active=active,
                        writer_ticks=ticks, writer_utc=writer_utc(ticks), write_count=count)

        async def write(marker):
            await nodes[0].write_value(ua.DataValue(ua.Variant(marker, ua.VariantType.Float)))

        events = asyncio.Queue(maxsize=32)

        class Handler:
            def datachange_notification(self, node, value, data):
                if events.full():
                    events.get_nowait()
                events.put_nowait(sample(data.monitored_item.Value))

        sub = await client.create_subscription(100, Handler(), queue_maxsize=32)
        try:
            await sub.subscribe_data_change(nodes[0], queuesize=8)
            await verify(read, events, write, report['marker'], args.seconds, report)
        finally:
            await sub.delete()


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ('endpoint', 'item', 'commit', 'installer-sha256'):
        parser.add_argument('--' + name, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--seconds', type=int, default=60)
    parser.add_argument('--temporary-write', metavar='FLOAT32', help='One test-only marker on the shared UA mirror')
    args = parser.parse_args(argv)
    try:
        validate_endpoint(args.endpoint)
        zone = zone_for(args.item)
        marker = marker_value(args.item, args.temporary_write) if args.temporary_write is not None else None
        if not (re.fullmatch(r'[a-fA-F0-9]{40}', args.commit)
                and re.fullmatch(r'[a-fA-F0-9]{64}', args.installer_sha256) and 1 <= args.seconds <= 300):
            raise ValueError('Supply full commit SHA, installer SHA-256 and 1..300 seconds')
    except ValueError as error:
        parser.error(str(error))

    report = dict(scope='remote_opcua_only', client=socket.gethostname(), started_utc=utc_now(),
                  endpoint=args.endpoint, item=args.item, zone=zone, marker=marker,
                  write_state='not_requested' if marker is None else 'not_attempted',
                  operator_supplied=dict(commit=args.commit, installer_sha256=args.installer_sha256))
    with args.output.open('x', encoding='utf-8') as output:
        try:
            asyncio.run(asyncio.wait_for(probe(args, report), args.seconds + 60))
            report['result'] = 'pass'
        except (Inconclusive, KeyboardInterrupt) as error:
            report.update(result='inconclusive', reason=str(error) or 'Interrupted')
        except Exception as error:
            report.update(result='fail', reason=f'{type(error).__name__}: {error}')
        report['finished_utc'] = utc_now()
        json.dump(report, output, ensure_ascii=False, indent=2, allow_nan=False)
    print(report['result'], report.get('reason', ''), args.output)
    return {'pass': 0, 'fail': 1, 'inconclusive': 2}[report['result']]


if __name__ == '__main__':
    raise SystemExit(main())
