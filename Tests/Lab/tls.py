"""A one-time CA and two independent loopback FTPS servers. Never touches macOS trust."""
import datetime as dt
import ipaddress
from cryptography import x509
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives import hashes,serialization
from pyftpdlib.handlers import TLS_FTPHandler
from pyftpdlib.servers import FTPServer

def start(root,users,loop):
    now=dt.datetime.now(dt.timezone.utc)
    ca_key=rsa.generate_private_key(public_exponent=65537,key_size=2048)
    key=rsa.generate_private_key(public_exponent=65537,key_size=2048)
    ca_name=x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME,"XTP disposable test CA")])
    name=x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME,"127.0.0.1")])
    def base(identity,pub):
        return (x509.CertificateBuilder().subject_name(identity).issuer_name(ca_name)
                .serial_number(x509.random_serial_number()).public_key(pub)
                .not_valid_before(now-dt.timedelta(minutes=5)).not_valid_after(now+dt.timedelta(days=1)))
    ca=base(ca_name,ca_key.public_key()).add_extension(x509.BasicConstraints(ca=True,path_length=0),critical=True).sign(ca_key,hashes.SHA256())
    cert=(base(name,key.public_key())
          .add_extension(x509.BasicConstraints(ca=False,path_length=None),critical=True)
          .add_extension(x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]),critical=False)
          .add_extension(x509.ExtendedKeyUsage([x509.ExtendedKeyUsageOID.SERVER_AUTH]),critical=False)
          .sign(ca_key,hashes.SHA256()))
    pem=serialization.Encoding.PEM
    (root/"ca.pem").write_bytes(ca.public_bytes(pem))
    (root/"cert.pem").write_bytes(cert.public_bytes(pem))
    (root/"server.key").write_bytes(key.private_bytes(pem,serialization.PrivateFormat.PKCS8,serialization.NoEncryption()))
    class Handler(TLS_FTPHandler):
        authorizer=users
        certfile=str(root/"cert.pem")
        keyfile=str(root/"server.key")
        tls_control_required=True
        tls_data_required=True
    class Implicit(Handler):
        def handle(self):
            self.secure_connection(self.ssl_context)
            super().handle()
    listeners=[]
    for tag,handler in [("ftps",Handler),("implicit",Implicit)]:
        server=FTPServer(("127.0.0.1",0),handler,ioloop=loop)
        (root/tag).write_text(str(server.socket.getsockname()[1]))
        listeners.append(server)
    return listeners
