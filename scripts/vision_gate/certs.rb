# Test certificates made fresh for each vision gate run, with Ruby's OpenSSL
# library so every runner makes them the same way (macOS system Ruby and
# Ubuntu's Ruby link different TLS libraries, but both make P-256 keys and
# SHA-256 signatures).
#
#   ca.pem                    run root CA (clients trust only this)
#   intermediate.pem          intermediate CA, signed by the root
#   app_chain.pem             localhost leaf + intermediate (AMBER_SERVER_SSL_CERT_FILE)
#   app_key.pem               the leaf's private key, PKCS#8 (AMBER_SERVER_SSL_KEY_FILE)
#   db_server.pem, db_server_key.pem
#                             database server leaf, signed by the root, naming
#                             localhost and 127.0.0.1 (the app URLs use 127.0.0.1)
require "openssl"
require "fileutils"

module VisionGate
  module Certs
    module_function

    def ec_key
      OpenSSL::PKey::EC.generate("prime256v1")
    end

    # PKCS#8 PrivateKeyInfo for an EC key, built by hand: Ruby 2.6's OpenSSL
    # binding writes only the SEC1 form.
    def pkcs8_pem(key)
      return key.private_to_pem if key.respond_to?(:private_to_pem)

      sec1 = key.to_der
      algorithm = OpenSSL::ASN1::Sequence([
        OpenSSL::ASN1::ObjectId("id-ecPublicKey"),
        OpenSSL::ASN1::ObjectId("prime256v1"),
      ])
      private_key_info = OpenSSL::ASN1::Sequence([
        OpenSSL::ASN1::Integer(0),
        algorithm,
        OpenSSL::ASN1::OctetString(sec1),
      ])
      body = [private_key_info.to_der].pack("m0").scan(/.{1,64}/).join("\n")
      "-----BEGIN PRIVATE KEY-----\n#{body}\n-----END PRIVATE KEY-----\n" # PEM labels only, no key material. secret-scan-gate:allow
    end

    def certificate(subject_cn, key, issuer_cert, issuer_key, extensions, serial)
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = serial
      cert.subject = OpenSSL::X509::Name.parse("/CN=#{subject_cn}")
      cert.issuer = issuer_cert ? issuer_cert.subject : cert.subject
      cert.public_key = public_key_of(key)
      cert.not_before = Time.now - 3600
      cert.not_after = Time.now + 30 * 24 * 3600
      factory = OpenSSL::X509::ExtensionFactory.new
      factory.subject_certificate = cert
      factory.issuer_certificate = issuer_cert || cert
      extensions.each do |name, value, critical|
        cert.add_extension(factory.create_extension(name, value, critical))
      end
      cert.sign(issuer_key || key, OpenSSL::Digest::SHA256.new)
      cert
    end

    # An EC key object holding only the public point, as Certificate#public_key= wants.
    # Keys are immutable on OpenSSL 3, so newer Ruby bindings read it back from DER.
    def public_key_of(key)
      return OpenSSL::PKey.read(key.public_to_der) if key.respond_to?(:public_to_der)

      public_only = OpenSSL::PKey::EC.new(key.group)
      public_only.public_key = key.public_key
      public_only
    end

    def make(directory)
      FileUtils.mkdir_p(directory)
      root_key = ec_key
      root = certificate("Amber vision gate root CA", root_key, nil, nil, [
        ["basicConstraints", "CA:TRUE", true],
        ["keyUsage", "keyCertSign,cRLSign", true],
        ["subjectKeyIdentifier", "hash", false],
      ], 1)
      intermediate_key = ec_key
      intermediate = certificate("Amber vision gate intermediate CA", intermediate_key, root, root_key, [
        ["basicConstraints", "CA:TRUE,pathlen:0", true],
        ["keyUsage", "keyCertSign,cRLSign", true],
        ["subjectKeyIdentifier", "hash", false],
        ["authorityKeyIdentifier", "keyid:always", false],
      ], 2)
      leaf_extensions = [
        ["basicConstraints", "CA:FALSE", true],
        ["keyUsage", "digitalSignature", true],
        ["extendedKeyUsage", "serverAuth", false],
        ["subjectAltName", "DNS:localhost,IP:127.0.0.1", false],
        ["subjectKeyIdentifier", "hash", false],
        ["authorityKeyIdentifier", "keyid:always", false],
      ]
      app_key = ec_key
      app_leaf = certificate("localhost", app_key, intermediate, intermediate_key, leaf_extensions, 3)
      db_key = ec_key
      db_leaf = certificate("localhost", db_key, root, root_key, leaf_extensions, 4)

      write = lambda do |name, text, mode = 0o644|
        path = File.join(directory, name)
        File.write(path, text)
        File.chmod(mode, path)
        path
      end
      {
        ca: write.call("ca.pem", root.to_pem),
        intermediate: write.call("intermediate.pem", intermediate.to_pem),
        app_chain: write.call("app_chain.pem", app_leaf.to_pem + intermediate.to_pem),
        app_key: write.call("app_key.pem", pkcs8_pem(app_key), 0o600),
        db_cert: write.call("db_server.pem", db_leaf.to_pem),
        db_key: write.call("db_server_key.pem", pkcs8_pem(db_key), 0o600),
      }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: certs.rb DIRECTORY" if ARGV.empty?
  VisionGate::Certs.make(ARGV[0]).each { |name, path| puts "#{name}=#{path}" }
end
