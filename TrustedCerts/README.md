# TrustedCerts

Optional. Certificate authority certificates (`.pem`, `.cer` or `.crt`) that the
connector should trust, for example your internal root and issuing CAs. Name the
folder in the fleet file (`TrustStore = 'TrustedCerts'`). Only files with those
three extensions are copied to the connectors; anything else in the folder is
ignored. When a fleet entry names this folder as its `TrustStore`, the
connector's copy of the folder is emptied before each copy (also in a dry run
and in `-Mode Stage`), so a certificate you delete here is not trusted again by
the next fresh install or `-ForceReinstall`. A folder with no such file empties
the connector's copy too (the plan warns about it); if no extra CA is wanted,
remove `TrustStore` from the entry instead.
