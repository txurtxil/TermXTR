// lib/src/ssh/windows_pack.dart
// v2.100.0: pack "Windows Admin" — 20 comandos PowerShell de
// TERM-RESEARCH-02 (16 solo lectura + 3 modifican + 1 reinicia).
// Los 4 con needsConfirm piden confirmación antes de enviarse.

import 'snippet.dart';

List<Snippet> windowsAdminPack(String hostId) => [
      Snippet(id: 'win-$hostId-01', name: "Win · Inventario", command: "Get-ComputerInfo | Select CsName,WindowsProductName,WindowsVersion,OsBuildNumber,CsTotalPhysicalMemory | Format-List", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-02', name: "Win · Uptime", command: "(Get-Date)-(Get-CimInstance Win32_OperatingSystem).LastBootUpTime | Select Days,Hours,Minutes", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-03', name: "Win · Discos espacio", command: "Get-Volume | Where DriveLetter | Select DriveLetter,SizeRemaining,Size | Format-Table -AutoSize", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-04', name: "Win · Discos salud", command: "Get-PhysicalDisk | Select FriendlyName,MediaType,HealthStatus,OperationalStatus,Size | Format-Table -AutoSize", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-05', name: "Win · Top procesos", command: "Get-Process | Sort CPU -Descending | Select -First 10 Id,ProcessName,CPU,WS | Format-Table -AutoSize", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-06', name: "Win · Matar proceso", command: "Stop-Process -Id <PID> -Force", needsConfirm: true, hostId: hostId),
      Snippet(id: 'win-$hostId-07', name: "Win · Servicios caídos", command: "Get-CimInstance Win32_Service -Filter \"StartMode='Auto' AND State<>'Running'\" | Select Name,State,StartMode", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-08', name: "Win · Estado servicio", command: "Get-Service <nombre> | Select Name,Status,StartType", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-09', name: "Win · Reiniciar servicio", command: "Restart-Service -Name <nombre> -Force", needsConfirm: true, hostId: hostId),
      Snippet(id: 'win-$hostId-10', name: "Win · Servicio automático", command: "Set-Service -Name <nombre> -StartupType Automatic", needsConfirm: true, hostId: hostId),
      Snippet(id: 'win-$hostId-11', name: "Win · Errores sistema 24h", command: "Get-WinEvent -FilterHashtable @{LogName='System';Level=1,2;StartTime=(Get-Date).AddHours(-24)} -MaxEvents 20 | Select TimeCreated,Id,ProviderName", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-12', name: "Win · Logins fallidos", command: "Get-WinEvent -FilterHashtable @{LogName='Security';Id=4625;StartTime=(Get-Date).AddHours(-24)} -MaxEvents 20", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-13', name: "Win · Adaptadores red", command: "Get-NetAdapter -Physical | Select Name,Status,LinkSpeed,MacAddress", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-14', name: "Win · IP y DNS", command: "Get-NetIPConfiguration | Select InterfaceAlias,IPv4Address,IPv4DefaultGateway,DNSServer | Format-List", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-15', name: "Win · Puertos escucha", command: "Get-NetTCPConnection -State Listen | Sort LocalPort | Select LocalAddress,LocalPort,OwningProcess", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-16', name: "Win · Probar puerto", command: "Test-NetConnection <host> -Port <puerto> | Select ComputerName,RemoteAddress,RemotePort,TcpTestSucceeded", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-17', name: "Win · DNS", command: "Resolve-DnsName <dominio> -Type A | Select Name,IPAddress", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-18', name: "Win · Parches", command: "Get-HotFix | Sort InstalledOn -Descending | Select -First 10 HotFixID,InstalledOn", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-19', name: "Win · Sesiones", command: "quser", needsConfirm: false, hostId: hostId),
      Snippet(id: 'win-$hostId-20', name: "Win · Reiniciar equipo", command: "Restart-Computer -Force", needsConfirm: true, hostId: hostId),
    ];
