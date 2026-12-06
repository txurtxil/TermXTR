package com.example.linux_container

import android.content.Context
import android.os.Build
import android.telephony.CellIdentityNr
import android.telephony.CellInfoGsm
import android.telephony.CellInfoLte
import android.telephony.CellInfoNr
import android.telephony.CellInfoWcdma
import android.telephony.CellSignalStrengthNr
import android.telephony.TelephonyManager
import org.json.JSONArray
import org.json.JSONObject

// v2.54.0 Atlas capa Antenas - auditoria celular completa: celda
// servidora + vecinas (GSM/LTE/NR), EARFCN/PCI/TAC/CI y nivel en dBm.
// Port de la tecnica de SignalMapper v1.1.0 (audit iterando getAllCellInfo).

object CellAudit {

    fun audit(context: Context): String {
        val arr = JSONArray()
        try {
            val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            val cells = tm.allCellInfo ?: return "[]"
            for (ci in cells) {
                val o = JSONObject()
                o.put("registered", ci.isRegistered)
                when (ci) {
                    is CellInfoLte -> {
                        o.put("type", "LTE")
                        o.put("ci", ci.cellIdentity.ci)
                        putSane(o, "tac", ci.cellIdentity.tac)
                        o.put("pci", ci.cellIdentity.pci)
                        o.put("earfcn", ci.cellIdentity.earfcn)
                        o.put("mcc", ci.cellIdentity.mccString ?: "")
                        o.put("mnc", ci.cellIdentity.mncString ?: "")
                        o.put("dbm", ci.cellSignalStrength.dbm)
                        o.put("level", ci.cellSignalStrength.level)
                        if (Build.VERSION.SDK_INT >= 29) {
                            val ss = ci.cellSignalStrength
                            putSane(o, "rsrp", ss.rsrp)
                            putSane(o, "rsrq", ss.rsrq)
                            putSane(o, "rssnr", ss.rssnr)
                            putSane(o, "cqi", ss.cqi)
                        }
                        if (Build.VERSION.SDK_INT >= 30) {
                            putSane(o, "ta", ci.cellSignalStrength.timingAdvance)
                            putSane(o, "bw", ci.cellIdentity.bandwidth)
                        }
                    }
                    is CellInfoWcdma -> {
                        o.put("type", "WCDMA")
                        o.put("cid", ci.cellIdentity.cid)
                        o.put("lac", ci.cellIdentity.lac)
                        o.put("uarfcn", ci.cellIdentity.uarfcn)
                        o.put("psc", ci.cellIdentity.psc)
                        o.put("mcc", ci.cellIdentity.mccString ?: "")
                        o.put("mnc", ci.cellIdentity.mncString ?: "")
                        o.put("dbm", ci.cellSignalStrength.dbm)
                        o.put("level", ci.cellSignalStrength.level)
                    }
                    is CellInfoGsm -> {
                        o.put("type", "GSM")
                        o.put("cid", ci.cellIdentity.cid)
                        o.put("lac", ci.cellIdentity.lac)
                        o.put("arfcn", ci.cellIdentity.arfcn)
                        o.put("mcc", ci.cellIdentity.mccString ?: "")
                        o.put("mnc", ci.cellIdentity.mncString ?: "")
                        o.put("dbm", ci.cellSignalStrength.dbm)
                        o.put("level", ci.cellSignalStrength.level)
                    }
                    is CellInfoNr -> {
                        if (Build.VERSION.SDK_INT >= 29) {
                            o.put("type", "NR")
                            val id = ci.cellIdentity as CellIdentityNr
                            o.put("nci", id.nci)
                            putSane(o, "tac", id.tac)
                            o.put("pci", id.pci)
                            o.put("nrarfcn", id.nrarfcn)
                            o.put("mcc", id.mccString ?: "")
                            o.put("mnc", id.mncString ?: "")
                            o.put("dbm", ci.cellSignalStrength.dbm)
                            o.put("level", ci.cellSignalStrength.level)
                            if (Build.VERSION.SDK_INT >= 29) {
                                val ss = ci.cellSignalStrength as CellSignalStrengthNr
                                putSane(o, "rsrp", ss.csiRsrp)
                                putSane(o, "rsrq", ss.csiRsrq)
                                putSane(o, "sinr", ss.csiSinr)
                            }
                        }
                    }
                    else -> {
                        o.put("type", ci.javaClass.simpleName)
                    }
                }
                arr.put(o)
            }
        } catch (e: SecurityException) {
            val err = JSONObject()
            err.put("error", "Faltan permisos de telefono/ubicacion")
            return err.toString()
        } catch (e: Exception) {
            val err = JSONObject()
            err.put("error", e.message ?: "audit fallo")
            return err.toString()
        }
        return arr.toString()
    }

    // Red del dispositivo: IPs propias, gateway, DNS, operador, tipo.
    fun netInfo(context: Context): String {
        val o = JSONObject()
        try {
            val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE)
                    as android.net.ConnectivityManager
            val tm = context.getSystemService(Context.TELEPHONY_SERVICE)
                    as android.telephony.TelephonyManager
            val lp = cm.getLinkProperties(cm.activeNetwork)
            val ips = JSONArray()
            lp?.linkAddresses?.forEach { ips.put(it.address.hostAddress ?: "") }
            o.put("ips", ips)
            o.put("iface", lp?.interfaceName ?: "")
            val gw = JSONArray()
            lp?.routes?.forEach { if (it.isDefaultRoute) gw.put(it.gateway?.hostAddress ?: "") }
            o.put("gateway", gw)
            val dns = JSONArray()
            lp?.dnsServers?.forEach { dns.put(it.hostAddress ?: "") }
            o.put("dns", dns)
            o.put("opName", tm.networkOperatorName ?: "")
            o.put("opCode", tm.networkOperator ?: "")
            o.put("simOp", tm.simOperatorName ?: "")
            o.put("roaming", tm.isNetworkRoaming)
            o.put("netType", tm.dataNetworkType)
            o.put("dataState", tm.dataState)
        } catch (e: SecurityException) {
            o.put("error", "permiso telefono/ubicacion")
        } catch (e: Exception) {
            o.put("error", e.message ?: "netInfo fallo")
        }
        return o.toString()
    }

    // Banda humana desde EARFCN (LTE) o NR-ARFCN (5G), tablas comunes EU.
    fun bandOf(type: String, earfcn: Int): String {
        if (type == "LTE") {
            return when (earfcn) {
                in 0..599 -> "B1 (2100)"
                in 600..1199 -> "B2 (1900)"
                in 1200..1949 -> "B3 (1800)"
                in 1950..2399 -> "B4 (AWS)"
                in 2400..2649 -> "B5 (850)"
                in 2750..3449 -> "B7 (2600)"
                in 3450..3799 -> "B8 (900)"
                in 5010..5179 -> "B12 (700)"
                in 5180..5279 -> "B13 (700)"
                in 5280..5379 -> "B14 (700)"
                in 5730..5849 -> "B17 (700)"
                in 5850..5999 -> "B18 (850)"
                in 6000..6149 -> "B19 (850)"
                in 6150..6449 -> "B20 (800)"
                in 6450..6599 -> "B21 (1500)"
                in 6600..7399 -> "B25 (1900)"
                in 7580..8039 -> "B26 (850)"
                in 8040..8689 -> "B28 (700)"
                in 8690..9039 -> "B29 (700)"
                in 9040..9209 -> "B30 (2300)"
                in 9210..9659 -> "B31 (450)"
                in 9660..9769 -> "B32 (1500)"
                in 13100..13199 -> "B38 (2600 TDD)"
                in 36000..36199 -> "B40 (2300 TDD)"
                in 36200..36349 -> "B41 (2500 TDD)"
                in 36450..36599 -> "B42 (3500 TDD)"
                in 36600..36699 -> "B43 (3700 TDD)"
                in 69333..69899 -> "B46 (5200)"
                in 49900..49999 -> "B48 (3500 TDD)"
                in 28500..29000 -> "B65 (2100)"
                in 42200..43400 -> "B66 (AWS)"
                in 55340..56670 -> "B71 (600)"
                in 68900..68999 -> "B75 (1500+)"
                in 139800..140200 -> "B78?"
                else -> "EARFCN $earfcn"
            }
        }
        if (type == "NR") {
            return when (earfcn) {
                in 151600..152000 -> "n1"
                in 361000..362000 -> "n3"
                in 620000..680000 -> "n78 (3500)"
                in 690000..700000 -> "n79 (4700)"
                in 121100..123400 -> "n28 (700)"
                in 140600..141200 -> "n5?"
                else -> "NR-ARFCN $earfcn"
            }
        }
        return ""
    }
}

private fun putSane(o: JSONObject, key: String, v: Int) {
    if (v != Int.MAX_VALUE) o.put(key, v)
}
