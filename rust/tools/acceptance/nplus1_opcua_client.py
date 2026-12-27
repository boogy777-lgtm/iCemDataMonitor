#!/usr/bin/env python3
"""Independent UA wire smoke; optional dependency asyncua==2.1.0.

Run from repository root; --host and --fixture must identify existing files.
Only child processes and temporary fixture/config files are changed.
"""
import argparse,asyncio,json,pathlib,platform,shutil,socket,struct,subprocess,tempfile,time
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

def main(a):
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
 p.add_argument('--x509-only',action='store_true',help='Only run the SignAndEncrypt X.509 trust and operator checks')
 main(p.parse_args())
