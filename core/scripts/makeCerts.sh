#!/bin/bash
# Generate a CA, a server and a client certificate for TLS_MODE (core/utils/tls.q).
#
# Usage: ./core/scripts/makeCerts.sh [-o dir] [-n name,name,...]
#   -o  output directory (default $HOME/certs)
#   -n  DNS names the server certificate is valid for, as subjectAltName entries: every host a peer dials.
#       On Compose and Helm that is every service name (tp, rdb, hdb, gw, ...) plus localhost, which the
#       readiness checks dial; without -n the certificate has no subjectAltName (CN=Foobar), so a client
#       that verifies the server's name needs TLS_HOST pinned to a name it does hold, or SSL_VERIFY_SERVER=NO.
# Writes ca-cert.pem (the CA every client trusts: SSL_CA_CERT_FILE), server-cert.pem and server-private-key.pem
# (SSL_CERT_FILE, SSL_KEY_FILE), and client-cert.pem and client-private-key.pem.
out="$HOME/certs"; names=""
while getopts 'o:n:h' flag; do
  case $flag in
    o) out=$OPTARG ;;
    n) names=$OPTARG ;;
    *) sed -n '2,11p' "$0"; exit 1 ;;
  esac
done
mkdir -p "$out" && cd "$out" || exit 1
san=""
if [ -n "$names" ]; then
  san="subjectAltName=$(printf 'DNS:%s,' ${names//,/ } | sed 's/,$//')"
  printf '%s\n' "$san" > server.ext
fi

# create private key for CA (certificate authority)
# ca-private-key.pem will be used by the CA to sign all certificates, must be kept secret
openssl genrsa -out ca-private-key.pem 2048
# create self-signed X509 certificate, ca-cert.pem, for CA (certificate authority)
openssl req -x509 -new -nodes -key ca-private-key.pem -sha256 -days 365 -out ca-cert.pem -subj /C=US/ST=CA/L=Somewhere/O=Someone/CN=FoobarCA

# create server private key (server-private-key.pem)
openssl genrsa -out server-private-key.pem 2048
# create servers certificate signing request (CSR)
# CSR contains the common name(s) you want your certificate to secure, information about your company, and your public key (taken from provided private key)
# server.csr is used by CA (certificate authority) to issue a certificate for the server
openssl req -new -sha256 -key server-private-key.pem -subj /C=US/ST=CA/L=Somewhere/O=Someone/CN=Foobar -out server.csr
# create signed X509 certificate for the server (signed by CA), valid for the -n names when given
# server-cert.pem is the public server certificate that validates server has been trusted by the CA (certificate authority)
openssl x509 -req -in server.csr -CA ca-cert.pem -CAkey ca-private-key.pem -CAcreateserial -out server-cert.pem -days 365 -sha256 \
  ${san:+-extfile server.ext}

# create client private key (client-private-key.pem)
openssl genrsa -out client-private-key.pem 2048
# create clients certificate signing request (CSR)
# CSR contains the common name(s) you want your certificate to secure, information about your company, and your public key (taken from provided private key)
# client.csr is used by CA (certificate authority) to issue a certificate for the client
openssl req -new -sha256 -key client-private-key.pem -subj /C=US/ST=CA/L=Somewhere/O=Someone/CN=Foobar -out client.csr
# create X509 certificate for the client (signed by CA)
# client-cert.pem is the public client certificate that validates client has been trusted by the CA (certificate authority)
openssl x509 -req -in client.csr -CA ca-cert.pem -CAkey ca-private-key.pem -CAcreateserial -out client-cert.pem -days 365 -sha256
