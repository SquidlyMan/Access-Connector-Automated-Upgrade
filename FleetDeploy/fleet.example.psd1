@{
    # Fleet definition for Invoke-AccessConnectorUpgrade.ps1.
    # Copy this file to fleet.psd1 (or fleet.<name>.psd1) and edit it.
    # NO PASSWORDS BELONG IN THIS FILE. They are asked for at run time.
    #
    # Which file is used (first match wins):
    #   -FleetConfig <path>, -Fleet <name> (fleet.<name>.psd1),
    #   fleet.<this computer name>.psd1, fleet.<this computer domain>.psd1, fleet.psd1

    # StagingRoot: the folder that holds Installers, Configs, ChildCerts, TrustedCerts
    # and 'Silent Install'. Leave it out to use the parent of this FleetDeploy folder,
    # so the same file works from macOS (/Volumes/...) and Windows (\\server\share\...).
    # All paths below are relative to the staging root.
    # StagingRoot = '\\fileserver.example.local\Deploy\AccessConnector'

    # StagingFolders (optional): where other copies of the staging folder live. When a
    # tenant's files are not in the copy the tool is run from, the error names the copy
    # that has them. A path without a drive or server is tried below every mounted
    # volume (macOS) or drive (Windows).
    # StagingFolders = @(
    #     'Deploy/AccessConnector'
    #     '\\fileserver.example.local\Deploy\AccessConnector'
    # )

    CentralLogRoot = 'FleetDeploy\FleetLogs'                 # summary CSV + logs copied back
    InstallScript  = 'Silent Install\Install-AccessConnector.ps1'

    # JavaPatchDir (optional): folder holding the vendor Java4shellPatch.bat (HW-283446,
    # for connector 26.05 and 26.10). Leave it out for versions that do not need it.
    JavaPatchDir   = 'Installers\Java4shellPatch'

    # StepInstallers (optional): installers of in-between versions, for connectors whose
    # version has no listed direct upgrade to their group's installer (the supported paths
    # are in upgrade-paths.psd1 beside the scripts). Each run takes one step per connector
    # and ends with RUN AGAIN; run the same command again. Paths are relative to the staging
    # root; a file whose name carries no version is given as a table. Not used with
    # -Mode Stage, and no step is taken with -Parallel.
    # StepInstallers = @(
    #     'Installers\<installer of an in-between version>.exe'
    #     @{ Installer = 'Installers\<installer>.exe'; InstallerVersion = '<its version>' }
    # )

    # Each entry below is a CONNECTOR GROUP: connectors that get the same installer,
    # configuration file, services and certificate. Usually that is every connector of
    # a tenant. To give one connector, or a few, different services, put them in an
    # entry of their own with the same ConfigFile and a different Name and Services.
    # List each connector in one entry only.
    #
    # Entries run top to bottom; connectors inside an entry run one at a time, in the
    # order listed, so an entry with two or more connectors keeps one online.
    Tenants = @(
        @{
            # A tenant whose connectors run all four services, including Kerberos Auth.
            Name                = 'TENANT1'
            Installer           = 'Installers\Access-Connector-Installer.exe'   # the version to install
            InstallerVersion    = '26.10.0.0'      # optional: version of that installer
            ExpectVersionPrefix = '26.10'          # optional: health check on the installed version
            ConfigFile          = 'Configs\tenant1-es-config.json'
            TrustStore          = 'TrustedCerts'   # optional: folder of .pem/.cer/.crt files
            Pfx                 = 'ChildCerts\connector.example.local.pfx'      # Kerberos only
            Services            = 'DirectorySyncService,UserAuthService,KerberosAuthService,VirtualAppService'
            ServiceAccount      = 'EXAMPLE\svc-access'                          # Kerberos / Virtual App
            Syslog              = 'syslog.example.local:514'                    # optional
            ForceReinstall      = $false           # $true = same version: uninstall, then fresh install
            Connectors = @(
                @{ Host = 'connector1.example.local'; SshUser = 'administrator' }
                @{ Host = 'connector2.example.local'; SshUser = 'administrator' }
            )
        }

        @{
            # A group whose connectors run three services and no Kerberos: no Pfx.
            # For a single connector with its own services, list just that one
            # connector under Connectors.
            Name                = 'TENANT2'
            Installer           = 'Installers\Access-Connector-Installer.exe'
            InstallerVersion    = '26.10.0.0'
            ExpectVersionPrefix = '26.10'
            ConfigFile          = 'Configs\tenant2-es-config.json'
            TrustStore          = 'TrustedCerts'
            Services            = 'DirectorySyncService,UserAuthService,VirtualAppService'
            ServiceAccount      = 'EXAMPLE\svc-access'
            ForceReinstall      = $false

            # Optional installer settings. Leave any of them out to use the installer default.
            # InstallDir        = 'D:\Program Files'      # the connector goes in <InstallDir>\Access Connector
            # EnableFips        = $false                  # FedRAMP tenants only; cannot change after install
            # DirectorySyncPort = 8080
            # UserAuthPort      = 8090
            # KerberosAuthPort  = 443
            # VirtualAppPort    = 8008
            # ProxyHost         = 'proxy.example.local'   # outbound proxy; the others need it
            # ProxyPort         = 3128
            # ProxyUser         = 'EXAMPLE\svc-proxy'     # its password is asked at run time
            # NonProxyHosts     = 'host1.example.local|host2.example.local'
            Connectors = @(
                @{ Host = 'connector3.example.local' }                          # SshUser defaults to administrator
                @{ Host = 'connector4.example.local' }
            )
        }
    )
}
