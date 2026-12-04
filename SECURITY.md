# Security policy

## Supported versions

Only the latest release is supported. Security fixes go into the next release; older releases are not patched. The scripts in `Prerequisites` carry versions of their own: the supported one is the one in the latest release.

| Version | Supported |
|---|---|
| The latest release | Yes |
| Older releases | No |

## Reporting a vulnerability

Report it privately, through GitHub's private vulnerability reporting: on the repository's **Security** tab, choose **Report a vulnerability** ([direct link](https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/security/advisories/new)). Do not open a public issue for it, and do not describe it in a public place until a fix is released.

In a report, and in any issue, never attach or paste:

- an `es-config.json` file, or any of its contents;
- a PFX file, a private key or a keytab;
- a password, even one you have since changed;
- a vendor installer log (`AccessConnector_MSI_*.log`) the tool has not cleaned, or any of its `Adding AW... property` lines: they can hold encoded passwords.

Give the tool's version, the mode and the lines of output that show the problem, with host, tenant, domain and account names replaced (`connector1.example.local`, `TENANT1`, `EXAMPLE\svc-access`).

This is a community project, kept up on a best-effort basis: there is no security team and no promised response time.

## The connector itself

A vulnerability in the Access Connector or in its installer, rather than in this tool, is Omnissa's to fix: report it to [Omnissa Security Response](https://www.omnissa.com/omnissa-security-response).

## How the tool handles secrets

[docs/Security.md](docs/Security.md) says how the tool handles passwords, keys and files, which refusals protect passwords, how the staging folder on each connector is locked, and what the tool changes in Active Directory.
