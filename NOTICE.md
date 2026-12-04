# Notice

## Trademarks and affiliation

**Access Connector Automated Upgrade** is an independent, community-developed tool. It is **not** an Omnissa product, and it is **not affiliated with, endorsed by, sponsored by, or supported by Omnissa, LLC** in any way.

"Omnissa", "Omnissa Access", "Workspace ONE", and related names, marks, and logos are trademarks or registered trademarks of Omnissa, LLC (or its affiliates). These marks are used in this project solely in a nominative, descriptive sense: to identify the third-party product this tool works with. No trademark licence is granted or implied, and no sponsorship or endorsement by Omnissa, LLC should be inferred. Other names used here, such as VMware, Microsoft, Windows and PowerShell, are trademarks of their respective owners.

## Support

If you are looking for official Omnissa products, documentation, or support, visit [omnissa.com](https://www.omnissa.com/). Do **not** contact Omnissa support about this tool.

- **This tool:** questions and problems go to the repository's [GitHub issues](https://github.com/SquidlyMan/Access-Connector-Automated-Upgrade/issues/new/choose), never with a secret in them (README, "Questions and problems"). A vulnerability in the tool is reported privately ([SECURITY.md](SECURITY.md)).
- **The connector itself** remains Omnissa's to support. If an Access Connector is broken, after a run of this tool or not, contact Omnissa support as you would for any connector, with the version of the installer you ran and the logs: `FleetDeploy/FleetLogs` on the admin machine (SSH modes) or `C:\ProgramData\AccessConnectorUpdate\Logs` on the connector. The tool runs Omnissa's own installer in its silent mode, and removes the passwords from the installer's log after each install; do not send a copy it has not cleaned.

## No warranty

This software is provided **"as is"**, without warranty of any kind, express or implied, as set out in the [MIT License](LICENSE). You assume all risk arising from its use, including any effect on your connectors and on your Omnissa Access tenants. Test it in a lab first, and take a snapshot or backup of each connector before you change it.

Your use of Omnissa software, the connector installer included, is subject to your own agreement with Omnissa, LLC.
