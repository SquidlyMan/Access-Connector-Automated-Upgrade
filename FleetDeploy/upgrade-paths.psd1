@{
    # Supported upgrade paths of the Omnissa Access Connector, for
    # Invoke-AccessConnectorUpgrade.ps1. Data only: the tool carries no
    # connector version in its code. Read on the admin machine only; what a
    # connector needs travels in job.json.
    #
    # Edit this file when the vendor publishes a release, and write in Source
    # who confirmed the change and in Read when. Each Source says what it was
    # taken from: the installer packages, the hotfix zip's file name, an
    # upgrade guide of December 2026 that reports the vendor pages it names,
    # or the owner's word (2026-12-13, 2026-12-14), with the vendor page he
    # quoted where he named one. Apart from the two pages the owner quoted on
    # 2026-12-14, nobody on this project has opened the vendor pages named
    # below.
    #
    # Versions are compared by their first three numbers: a two-number version
    # (26.10) covers every release that starts with those two numbers.
    FormatVersion = 1

    # Paths: Version is what an installer installs; From lists the installed
    # versions that installer upgrades in place. Product is the product name
    # that installer registers (read from the installer packages, 2026-12-12
    # and 2026-12-13). Requires: what that installer demands of the server.
    # Notes: printed for a run that installs that version.
    Paths = @(
        @{
            Version = '23.09.0.0'
            From    = @('21.08', '22.05', '22.09')
            Product = 'Workspace ONE Access Connector'
            Source  = 'the owner, 2026-12-14: the shortest documented path to 26.10 starts 21.08 to 23.09, and 23.09 also upgrades from 22.05 and 22.09 (no vendor page named for these steps)'
            Read    = '2026-12-14'
        }
        @{
            Version = '24.07'
            From    = @('22.05', '22.09.0.0', '22.09.1.0', '23.09.0.0')
            Product = 'Workspace ONE Access Connector'
            Source  = 'Upgrading Omnissa Access Connector 24.07, as reported in the upgrade guide of December 2026, p.2'
            Read    = '2026-12-04'
        }
        @{
            Version = '24.12.0.0'
            From    = @('23.09.0.0', '24.07.0.0')
            Product = 'Access Connector'
            Source  = 'Upgrading Omnissa Access Connector 24.12, as reported in the upgrade guide of December 2026, p.2'
            Read    = '2026-12-04'
        }
        @{
            Version = '24.12.1.0'
            From    = @('23.09.0.0', '24.07.0.0', '24.12.0.0')
            Product = 'Access Connector'
            Source  = 'the owner, 2026-12-14, quoting https://docs.omnissa.com/workspaceoneaccess_connector_upgrade-V24.12/UpgradingtoWorkspaceONEAccessConnector/ (to 24.12.1.0 from 24.12.0.0, 24.07.0.0 or 23.09.0.0); Upgrading Omnissa Access Connector 24.12, as reported in the upgrade guide of December 2026, p.2'
            Read    = '2026-12-14'
        }
        @{
            Version = '26.05'
            From    = @('24.12.0.0', '24.12.1.0')
            Product = 'Access Connector'
            Source  = 'the owner, 2026-12-14: 24.12.1.0 to 26.05 or 26.10 (no vendor page named for this step); Omnissa Access Connector 26.05 Release Notes, as reported in the upgrade guide of December 2026, p.2'
            Read    = '2026-12-14'
        }
        @{
            Version  = '26.10'
            From     = @('24.12.0.0', '24.12.1.0', '26.05')
            Product  = 'Access Connector'
            Source   = 'the owner, 2026-12-14, quoting https://docs.omnissa.com/access-connector-release-notes-V26.05/access-connector-release-notes/ (to 26.10 from 26.05, 24.12.1.0 and 24.12.0.0); Upgrading Omnissa Access Connector 26.10, as reported in the upgrade guide of December 2026, p.2'
            Read     = '2026-12-14'
            Requires = @{
                WindowsBuilds = @(14393, 17763, 20348, 26100)
                Source        = 'launch condition of the 26.10 installer package; upgrade guide of December 2026, p.4 (Windows Server 2016, 2019, 2022, 2025)'
                Read          = '2026-12-13'
            }
            Notes    = @('Record changed Java memory values of the services first and set them again afterwards (upgrade guide of December 2026, p.4).')
        }
    )

    # Patch: the versions the hotfix in the fleet file's JavaPatchDir is for.
    # It is applied only to a connector that ends a run on one of them.
    Patch = @{
        AppliesTo = @('26.05', '26.10')
        Source    = 'upgrade guide of December 2026, p.8 (the advisory as its author read it on 2026-12-04); owner 2026-12-13; file name of the hotfix zip'
        Read      = '2026-12-13'
    }

    # OnPremises: the last connector version an on-premises Access release
    # supports. A run or a path above it gets a warning, never a stop.
    # Source is shown on screen, so it names the site only. What was read there
    # on 2026-12-19: connector 26.10 is compatible with on-premises Access 26.10
    # and not supported with 26.07, 24.12.2 and 24.12.1; connector 26.05 is
    # compatible with all four; both are compatible with Access Hosted (latest).
    # On premises: https://interopmatrix.omnissa.com/Interoperability?col=514,&row=513,
    # Hosted:      https://interopmatrix.omnissa.com/Interoperability?col=514,&row=515,
    # The release notes of connector 26.05 and 26.10 (docs.omnissa.com) agree.
    OnPremises = @{
        LastVersion = '26.05'
        Access      = 'Omnissa Access on premises 24.12.x to 26.07'
        Source      = 'Omnissa Interoperability Matrix, interopmatrix.omnissa.com'
        Read        = '2026-12-19'
    }

    # Unproven: starting versions no installer of which was read. They are
    # handled by the same rules and marked "not proven from this version".
    Unproven = @{
        Versions = @('21.08', '22.05', '22.09.0.0')
        Source   = 'no installer of these versions was read; 22.09.0.0 is handled like 22.09.1.0 (owner 2026-12-13); 21.08 upgrades to 23.09.0.0 (owner 2026-12-14)'
        Read     = '2026-12-14'
    }

    # ReinstallFrom: the starting versions the upgrade procedure names for the
    # uninstall-and-reinstall route (-ForceUninstallAndReinstall). Any other
    # starting version is allowed and marked "not proven".
    ReinstallFrom = @{
        Versions = @('22.05', '22.09', '23.09', '24.12')
        Source   = 'upgrade guide of December 2026, p.8 (field practice)'
        Read     = '2026-12-13'
    }
}
