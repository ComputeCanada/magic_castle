#!/opt/puppetlabs/puppet/bin/ruby

require 'openssl'
require 'yaml'

# OpenVox agents can advertise certificate renewal support. No other
# attributes (including requests for additional names or roles) are needed.
RENEWAL_OID = '1.3.6.1.4.1.34380.1.3.2'.freeze

def authorized?(certname, pem, inventory)
  csr = OpenSSL::X509::Request.new(pem)
  return false unless csr.subject.to_a.map { |oid, value, _| [oid, value] } == [['CN', certname]]
  return false unless csr.attributes.all? { |attr| attr.oid == RENEWAL_OID }

  host = YAML.safe_load_file(inventory).fetch('terraform').fetch('instances').fetch(certname)
  expected = OpenSSL::PKey::RSA.new(host.fetch('puppet_public_key'))
  csr.public_key.public_to_der == expected.public_to_der && csr.verify(expected)
rescue KeyError, TypeError, OpenSSL::OpenSSLError, Psych::Exception, SystemCallError
  false
end

if $PROGRAM_NAME == __FILE__
  exit authorized?(ARGV.fetch(0), STDIN.read, '/etc/puppetlabs/data/terraform_data.yaml')
end
