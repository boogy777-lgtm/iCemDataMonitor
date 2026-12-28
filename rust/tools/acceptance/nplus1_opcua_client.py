#!/usr/bin/env python3
"""Independent UA wire smoke; optional dependency asyncua==2.1.0.

Run from repository root; --host and --fixture must identify existing files.
Only child processes and temporary fixture/config files are changed.
"""
import argparse
import asyncio
import configparser
import json
import mmap
import os
import pathlib
import platform
import shutil
import socket
import struct
import subprocess
import tempfile
import time
import uuid

import asyncua
from asyncua import Client, ua

def stop(process):
    if process is not None and process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=3)


CLIENT_URI = 'urn:icem:test:client'


def issue_test_identities(root):
    """Keep disposable client keys outside the server's PKI and all evidence."""
    from datetime import datetime, timedelta, timezone
    import ipaddress
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

    pki = root / 'pki'
    for folder in ('own', 'private', 'users', 'trusted', 'rejected'):
        (pki / folder).mkdir(parents=True)

    def issue(name, uri, key_file, cert_file):
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, name)])
        now = datetime.now(timezone.utc)
        names = [x509.UniformResourceIdentifier(uri), x509.DNSName('localhost'),
                 x509.IPAddress(ipaddress.ip_address('127.0.0.1'))]
        if uri == CLIENT_URI:
            try:
                hostname = socket.gethostname().encode('idna').decode('ascii')
                if hostname.lower() != 'localhost':
                    names.append(x509.DNSName(hostname))
            except (OSError, ValueError):
                pass  # The machine name is optional on a loopback-only test.
        cert = (x509.CertificateBuilder().subject_name(subject).issuer_name(subject)
                .public_key(key.public_key()).serial_number(x509.random_serial_number())
                .not_valid_before(now - timedelta(minutes=5)).not_valid_after(now + timedelta(hours=2))
                .add_extension(x509.BasicConstraints(ca=False, path_length=None), True)
                .add_extension(x509.SubjectAlternativeName(names), False)
                .add_extension(x509.ExtendedKeyUsage([ExtendedKeyUsageOID.SERVER_AUTH,
                                                       ExtendedKeyUsageOID.CLIENT_AUTH]), False)
                .sign(key, hashes.SHA256()))
        key_file.write_bytes(key.private_bytes(serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
        cert_file.write_bytes(cert.public_bytes(serialization.Encoding.DER))

    issue('test server', 'urn:icem:host:opcua', pki / 'private/private.pem', pki / 'own/cert.der')
    issue('test client', CLIENT_URI, root / 'client.pem', root / 'client.der')
    for user in ('operator', 'other'):
        issue(user, 'urn:icem:test:' + user, root / (user + '.pem'), root / (user + '.der'))
    shutil.copyfile(root / 'operator.der', pki / 'users/operator.der')
    return pki


async def verify_x509(endpoint, root):
    from asyncua.crypto.security_policies import SecurityPolicyBasic256Sha256

    pki = root / 'pki'

    async def session(user, expected_error=None):
        client = Client(endpoint, timeout=3)
        client.application_uri = CLIENT_URI
        await client.set_security(SecurityPolicyBasic256Sha256, root / 'client.der', root / 'client.pem',
                                  server_certificate=str(pki / 'own/cert.der'),
                                  mode=ua.MessageSecurityMode.SignAndEncrypt)
        if user:
            await client.load_client_certificate(str(root / (user + '.der')))
            await client.load_private_key(str(root / (user + '.pem')))
        try:
            await client.connect()
        except ua.UaStatusCodeError as error:
            if error.code != expected_error:
                raise
            return ua.StatusCode(error.code).name
        try:
            if expected_error is not None:
                raise RuntimeError(f'Unexpected OPC UA login for {user!r}')
            ns = await client.get_namespace_index('urn:icem:bus:v1')
            value = await client.get_node(ua.NodeId('var4', ns)).read_value()
            if value != 1700000000:
                raise RuntimeError(f'Unexpected var4 value {value!r}')
            return value
        finally:
            await client.disconnect()

    checks = dict(policy='Basic256Sha256', mode='SignAndEncrypt')
    checks['untrusted_client'] = await session('operator', ua.StatusCodes.BadCertificateUntrusted)
    rejected = list((pki / 'rejected').glob('*.der'))
    if len(rejected) != 1 or rejected[0].read_bytes() != (root / 'client.der').read_bytes():
        raise RuntimeError('Expected only the test application certificate in rejected')
    rejected[0].rename(pki / 'trusted' / rejected[0].name)
    checks['COM_time'] = await session('operator')
    checks['wrong_operator'] = await session('other', ua.StatusCodes.BadIdentityTokenRejected)
    checks['anonymous'] = await session(None, ua.StatusCodes.BadIdentityTokenInvalid)
    checks['reconnected_COM_time'] = await session('operator')
    return checks


async def verify(endpoint, writer_ticks):
 async with Client(endpoint,timeout=4) as c:
  ns=await c.get_namespace_index('urn:icem:bus:v1')
  names=['var0','var4','var200','var400','var600','COM_writer_ticks','LAN_writer_ticks','RAW_writer_ticks','capture_generation','quality_scope']
  nodes=[c.get_node(ua.NodeId(name,ns)) for name in names]
  params=ua.ReadParameters();params.TimestampsToReturn=ua.TimestampsToReturn.Both
  params.NodesToRead=[ua.ReadValueId(NodeId=n.nodeid,AttributeId=ua.AttributeIds.Value) for n in nodes]
  data=await c.uaclient.read(params)
  assert [data[i].Value.VariantType for i in [0,1,2,3,4]]==[ua.VariantType.UInt16,ua.VariantType.Int32,ua.VariantType.Float,ua.VariantType.Float,ua.VariantType.UInt16]
  assert data[1].Value.Value==1700000000
  assert int.from_bytes(struct.pack('>f',data[2].Value.Value),'big')==0x7fc01234
  assert int.from_bytes(struct.pack('>f',data[3].Value.Value),'big')==0x80000000
  assert all(d.SourceTimestamp is None and d.ServerTimestamp is not None for d in data)
  assert data[2].StatusCode == ua.StatusCode(ua.StatusCodes.BadOutOfService)
  assert data[3].StatusCode == ua.StatusCode(ua.StatusCodes.Good)
  assert [data[i].Value.VariantType for i in [5,6,7]] == [ua.VariantType.Int64]*3
  assert [data[i].Value.Value for i in [5,6,7]] == writer_ticks
  assert data[8].Value.Value>0
  assert 'not_measurement_freshness' in data[9].Value.Value
  folder=c.get_node(ua.NodeId('Bus',ns)); children=await folder.get_children()
  assert len(children)==368,len(children)
  expected_ids={f'var{i}' for i in [*range(4),*range(4,600,2),*range(600,650)]}
  actual_ids={node.nodeid.Identifier for node in children}
  assert {name for name in actual_ids if isinstance(name,str) and name.startswith('var')}==expected_ids
  before=data[1].Value.Value
  await asyncio.sleep(.25)
  assert await nodes[1].read_value()==before
  try:await nodes[2].write_value(ua.Variant(99.,ua.VariantType.Float))
  except ua.UaStatusCodeError:pass
  else:raise AssertionError('writable source variable')
  class Handler:
   def __init__(self):self.event=asyncio.Event()
   def datachange_notification(self,node,value,data):self.event.set()
  h=Handler();sub=await c.create_subscription(100,h,queue_maxsize=4)
  await sub.subscribe_data_change(nodes[1],queuesize=1)
  await asyncio.wait_for(h.event.wait(),3)
  await sub.delete()
  return {'capture_generation':data[8].Value.Value,'namespace':ns,'browse_variables':len(children),'types':['UInt16','Int32','Float','Float','UInt16'],'nan_bits':'7fc01234','negative_zero_bits':'80000000','source_timestamps':'absent','server_timestamps':'present','inactive_LAN':'BadOutOfService','active_RAW':'Good','read_only':True,'subscription_initial_notification':True,'COM_time':before,'writer_ticks':{names[i]:data[i].Value.Value for i in [5,6,7]}}

async def verify_station(writer):
    """Run against the default network endpoint. Never send a write to an arbitrary URL."""
    host = socket.gethostname()
    endpoint = f'opc.tcp://{host}:4840/'
    # Query locally, then connect to the host name returned by discovery.
    discovery = await Client('opc.tcp://127.0.0.1:4840/', timeout=4).connect_and_get_server_endpoints()
    matches = [e for e in discovery if e.EndpointUrl.casefold() == endpoint.casefold()
               and e.SecurityMode == ua.MessageSecurityMode.None_
               and e.SecurityPolicyUri == 'http://opcfoundation.org/UA/SecurityPolicy#None'
               and any(t.TokenType == ua.UserTokenType.Anonymous for t in e.UserIdentityTokens)]
    if len(matches) != 1:
        raise RuntimeError(f'No unique station Anonymous/None endpoint for {endpoint}: {discovery}')
    # Use the discovered name without substituting a numeric address, even on
    # runners where IPv6 is preferred. Keep only the address families in logs.
    addresses = await asyncio.get_running_loop().getaddrinfo(host, 4840, type=socket.SOCK_STREAM)
    families = [socket.AddressFamily(row[0]).name for row in addresses]
    print('Station address families', families, flush=True)
    async with Client(matches[0].EndpointUrl, timeout=10) as client:
        connection = client.uaclient.protocol.transport.get_extra_info('socket')
        connected = socket.AddressFamily(connection.family).name
        print('Station connected via', connected, flush=True)
        ns = await client.get_namespace_index('urn:icem:bus:v1')
        folder = client.get_node(ua.NodeId('Bus', ns))
        generation = client.get_node(ua.NodeId('capture_generation', ns))
        # A listener can be ready before acquisition has populated the model.
        while await generation.read_value() == 0:
            await asyncio.sleep(.05)
        children = {node.nodeid.Identifier: node for node in await folder.get_children()}
        value = children['var6']
        if await value.read_value() != 1.0 or await children['var4'].read_value() != 1700000000:
            raise RuntimeError('Unexpected Bus fixture before the subscription')

        class Handler:
            def __init__(self):
                self.initial = asyncio.Event()
                self.updated = asyncio.Event()

            def datachange_notification(self, node, sample, data):
                if sample == 1.0:
                    self.initial.set()
                elif sample == 2.0:
                    self.updated.set()

        events = Handler()
        sub = await client.create_subscription(100, events, queue_maxsize=4)
        try:
            await sub.subscribe_data_change(value, queuesize=2)
            await asyncio.wait_for(events.initial.wait(), 4)
            await writer('write 7 16384', 'WRITTEN')  # COM var6 CDAB, upper word 0x4000
            await asyncio.wait_for(events.updated.wait(), 4)
        finally:
            await sub.delete()

        # Freeze the producer mutex to observe the short-lived write deterministically.
        await writer('hold', 'HELD')
        try:
            while await children['capture_status'].read_value() != 'retained':
                await asyncio.sleep(.05)
            before = await generation.read_value()
            await value.write_value(ua.DataValue(ua.Variant(99.0, ua.VariantType.Float)))
            held = await value.read_data_value(raise_on_bad_status=False)
            if held.Value.Value != 99.0 or held.StatusCode.value != ua.StatusCodes.UncertainLastUsableValue:
                raise RuntimeError(f'Unexpected write or quality while retaining the last capture: {held}')
            try:
                await generation.write_value(ua.DataValue(ua.Variant(0, ua.VariantType.UInt64)))
            except ua.UaStatusCodeError as error:
                if error.code not in (ua.StatusCodes.BadUserAccessDenied, ua.StatusCodes.BadNotWritable):
                    raise
            else:
                raise RuntimeError('Server accepted a write to capture metadata')
        finally:
            await writer('release', 'RELEASED')
        while (after := await generation.read_value()) <= before:
            await asyncio.sleep(.05)
        if await value.read_value() != 2.0:
            raise RuntimeError('New MMF generation did not restore COM var6')
        return dict(endpoint=matches[0].EndpointUrl, anonymous=True, security='None',
                    address_families=families, connected_via=connected,
                    browse_count=len(children), subscription=[1.0, 2.0], temporary_write=99.0,
                    retained_quality=held.StatusCode.name, metadata_read_only=True,
                    restored=2.0, generation_before=before, generation_after=after)


async def run_station(a, root, log):
    """Use private station files, names and the existing .NET MMF producer."""
    if os.name != 'nt' or pathlib.Path(r'C:\ProgramData\Halliburton\iCem\DataMonitoring\Data.dat').exists():
        raise RuntimeError('Station probe requires an isolated Windows runner without existing station data')
    ini, bus = root / 'config.ini', root / 'Data.dat'
    env = dict(os.environ, PROGRAMDATA=str(root / 'program'), LOCALAPPDATA=str(root / 'local'))
    name = 'icem-ua-' + uuid.uuid4().hex
    mapping, mutex = 'Local\\' + name + '-map', 'Local\\' + name + '-mutex'
    command = [pathlib.Path(a.host).resolve(), '--station-config', ini, '--bus-map', mapping,
               '--bus-mutex', mutex, '--rpc-pipe', name]
    # Generate the real config instead of copying the expected flags into a test INI.
    subprocess.run([*command, '--duration-ms', '500'], cwd=root, env=env, check=True,
                   timeout=18, stdout=log, stderr=subprocess.STDOUT)
    config = configparser.ConfigParser(interpolation=None)
    config.read(ini, encoding='utf-8-sig')
    flags = {k: int(config['station'][k]) for k in ('modbus_on', 'web_on', 'opcda_on', 'lansniffer_on')}
    if any(flags.values()):
        raise RuntimeError(f'Unexpected station defaults: {flags}')
    config['station']['mmf_path'] = str(bus)
    with ini.open('w', encoding='utf-8-sig') as file:
        config.write(file, space_around_delimiters=False)
    shutil.copyfile(a.fixture, bus)
    producer = pathlib.Path(__file__).resolve().parents[2] / 'tests/support/BusProducer.ps1'
    child = await asyncio.create_subprocess_exec(
        'pwsh', '-NoProfile', '-File', producer, '-Path', bus, '-Map', mapping, '-Mutex', mutex,
        cwd=root, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=log)
    host = None

    async def writer(request, expected):
        if request:
            child.stdin.write((request + '\n').encode('ascii'))
            await child.stdin.drain()
        line = await asyncio.wait_for(child.stdout.readline(), 15)
        if line.strip() != expected.encode('ascii'):
            raise RuntimeError(f'BusProducer: expected {expected}, got {line!r}')

    try:
        await writer(None, 'READY')
        host = await asyncio.create_subprocess_exec(
            *command, '--duration-ms', '35000', cwd=root, env=env,
            stdout=asyncio.subprocess.PIPE, stderr=subprocess.STDOUT)
        while line := await host.stdout.readline():
            log.write(line)
            if b'Consumers:' in line:
                break
        if not all(token in line for token in (b'opcua=Some(Running)', b'opc-da=None', b'mqtt=None')):
            raise RuntimeError(f'Unexpected Host startup state: {line!r}')
        for port in (502, 8090):
            with socket.socket() as sock:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
                sock.bind(('0.0.0.0', port))  # Fails if a station TCP listener is active.
        checks = await asyncio.wait_for(verify_station(writer), 28)
        # BusProducer deliberately does not Flush. Compare another mapped view
        # while it is alive instead of depending on file-cache writeback.
        expected = bytearray(pathlib.Path(a.fixture).read_bytes())
        struct.pack_into('>H', expected, 64 + 7 * 2, 16384)
        with bus.open('rb') as file, mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ) as view:
            if view[:] != expected:
                raise RuntimeError('Bus bytes changed outside the test producer write')
        log.write((await host.communicate())[0])
        await writer('quit', 'BYE')
        if await child.wait() != 0 or host.returncode != 0:
            raise RuntimeError(f'Exit codes Host={host.returncode}, producer={child.returncode}')
        return dict(checks, disabled_by_default=flags, closed_ports=[502, 8090], mmf_preserved=True)
    finally:
        for process in (host, child):
            if process is not None and process.returncode is None:
                process.kill()
                await asyncio.wait_for(process.wait(), 5)


def station_main(a):
    output = pathlib.Path(a.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    result = dict(result='FAIL', client='asyncua ' + asyncua.__version__, platform=platform.platform(),
                  scope='Windows machine name, independent .NET MMF producer and Rust Host on one runner')
    try:
        with tempfile.TemporaryDirectory(prefix='icem-ua-station-') as tmp, output.with_suffix('.host.log').open('wb') as log:
            checks = asyncio.run(asyncio.wait_for(run_station(a, pathlib.Path(tmp).resolve(), log), 80))
            result.update(result='PASS', checks=checks, host_exit=0)
    except Exception as error:
        result.update(result='FAIL', error=repr(error))
        raise
    finally:
        output.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
        print(json.dumps(result))


def main(a):
 if a.station_only:
  return station_main(a)
 startup_seconds,test_seconds=15,15
 host_duration_ms=(startup_seconds+test_seconds+5)*1000
 pathlib.Path(a.output).parent.mkdir(parents=True,exist_ok=True)
 a.host=str(pathlib.Path(a.host).resolve())
 a.fixture=str(pathlib.Path(a.fixture).resolve())
 with tempfile.TemporaryDirectory(prefix='icem-ua-independent-') as t:
  t=pathlib.Path(t).resolve()
  with socket.socket() as s:s.bind(('127.0.0.1',0));port=s.getsockname()[1]
  with socket.socket() as s:s.bind(('127.0.0.1',0));mb=s.getsockname()[1]
  config=dict(bind=f'127.0.0.1:{port}',profile='loopback-anonymous-none',update_interval_ms=100)
  if a.x509_only:
   config.update(profile='sign-encrypt-x509',pki_dir=str(issue_test_identities(t)))
  cfg=t/'ua.json';cfg.write_text(json.dumps(config),encoding='utf-8')
  b=bytearray(pathlib.Path(a.fixture).read_bytes())
  for addr,bits in [(200,0x7fc01234),(400,0x80000000)]:
   b[64+addr*2:68+addr*2]=struct.pack('>HH',bits&65535,bits>>16)
  fixture=t/'bus.bin';fixture.write_bytes(b)
  with (t/'host.log').open('w+') as log:
   p=subprocess.Popen([a.host,'--modbus-fixture',str(fixture),'--bind',f'127.0.0.1:{mb}','--duration-ms',str(host_duration_ms),'--opcua-config',str(cfg)],stdout=log,stderr=log,cwd=t)
   try:
    deadline=time.monotonic()+startup_seconds
    while True:
     try:
      with socket.create_connection(('127.0.0.1',port),timeout=.1):break
     except OSError:
      if p.poll() is not None or time.monotonic()>deadline:log.seek(0);raise RuntimeError(log.read())
      time.sleep(.02)
    async def sessions():
     if a.x509_only:
      return await verify_x509(f'opc.tcp://127.0.0.1:{port}/',t)
     writer_ticks=[struct.unpack_from('<q',b,offset)[0] for offset in [10,19,28]]
     first=await verify(f'opc.tcp://127.0.0.1:{port}/',writer_ticks)
     reconnected=await verify(f'opc.tcp://127.0.0.1:{port}/',writer_ticks)
     assert reconnected['COM_time']==first['COM_time']
     assert reconnected['writer_ticks']==first['writer_ticks']
     assert reconnected['capture_generation']>=first['capture_generation']
     return dict(first,reconnected_session=True,reconnect_generation=reconnected['capture_generation'])
    first=asyncio.run(asyncio.wait_for(sessions(),test_seconds))
    if p.wait(timeout=host_duration_ms/1000+5)!=0:
     raise RuntimeError(f'OPC UA Host exit {p.returncode}')
    result={'result':'PASS','client':'asyncua '+asyncua.__version__,'platform':platform.platform(),'python_version':platform.python_version(),'scope':f'independent Python UA client -> real Rust UA server, {platform.system()} loopback fixture, no live MMF/hardware claim','checks':first,'host_exit':0}
    pathlib.Path(a.output).write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result))
   except Exception as error:
    pathlib.Path(a.output).write_text(json.dumps({'result':'FAIL','platform':platform.platform(),'error':str(error),'host_exit':p.poll()},indent=2)+'\n')
    log.flush();log.seek(0);print(log.read());raise
   finally:
    stop(p)
    log.flush();shutil.copyfile(t/'host.log',pathlib.Path(a.output).with_suffix('.host.log'))
if __name__ == '__main__':
 p=argparse.ArgumentParser()
 p.add_argument('--host',required=True)
 p.add_argument('--fixture',required=True)
 p.add_argument('--output',required=True)
 modes=p.add_mutually_exclusive_group()
 modes.add_argument('--x509-only',action='store_true',help='Only run the SignAndEncrypt X.509 trust and operator checks')
 modes.add_argument('--station-only',action='store_true',help='Test factory defaults with the Windows MMF producer')
 main(p.parse_args())
