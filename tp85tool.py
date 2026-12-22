#!/usr/bin/env python3
"""Interface en ligne de commande pour TP85 Tool sous macOS et Windows."""
import argparse
import getpass
import json
import subprocess
import sys
import time

from tp85app import run_action


def parser():
    cli = argparse.ArgumentParser(description="TP85 Tool pour OXHOO TP85 / TP90")
    target = cli.add_mutually_exclusive_group(required=True)
    target.add_argument("--ip", help="adresse IPv4 de l’imprimante")
    target.add_argument("--usb", action="store_true", help="utiliser l’USB")
    target.add_argument("--list-usb", action="store_true", help="lister les imprimantes compatibles")
    cli.add_argument("--port", type=int, default=9100)
    cli.add_argument("--vid", type=lambda x: int(x, 16))
    cli.add_argument("--pid", type=lambda x: int(x, 16))
    cli.add_argument("--usb-id", help="identifiant complet obtenu avec --list-usb")
    cli.add_argument("-v", "--verbose", action="store_true", help="journal sans les valeurs échangées")
    sub = cli.add_subparsers(dest="cmd")
    sub.add_parser("info", help="lire la configuration, sans les mots de passe")
    sub.add_parser("status", help="résumé de l’état")
    sub.add_parser("scan", help="rechercher les réseaux depuis l’imprimante")
    sub.add_parser("test", help="imprimer un ticket de test")
    sub.add_parser("config-page", help="imprimer la page de configuration")
    sub.add_parser("wifi-default", help="effacer les réglages Wi-Fi")
    change = sub.add_parser("switch", help="changer d’interface et redémarrer l’imprimante par USB")
    change.add_argument("target", choices=["wifi", "eth"])
    for mode in ("wifi", "ap"):
        cmd = sub.add_parser(mode, help="rejoindre un réseau" if mode == "wifi" else "créer un point d’accès")
        cmd.add_argument("--ssid", required=True)
        cmd.add_argument("--password", help="sinon, saisie masquée au clavier")
        if mode == "wifi":
            cmd.add_argument("--auth", type=str.upper, choices=["OPEN", "SHARED", "WPAPSK", "WPA2PSK"], default="WPA2PSK")
            cmd.add_argument("--encry", type=str.upper, choices=["TKIP", "AES"], default="AES")
            cmd.add_argument("--static-ip", default="")
            cmd.add_argument("--gateway", default="")
            cmd.add_argument("--netmask", default="")
            cmd.add_argument("--wep-keyid", type=int, default=1)
        else:
            cmd.add_argument("--ip-ap", default="192.168.1.1")
            cmd.add_argument("--channel", type=int, default=6)
    for cmd in ("getval", "setval", "do"):
        item = sub.add_parser(cmd)
        item.add_argument("name")
        if cmd == "setval":
            item.add_argument("value")
    return cli


def call(body, *, timeout=None):
    reply = run_action(body) if timeout is None else run_action(body, timeout=timeout)
    if body.get("verbose") and reply.get("log"):
        log = reply["log"]
        if not reply["ok"]:
            # Les deux moteurs terminent le journal par l’erreur affichée par l’appelant.
            error = reply["data"]["error"]
            if log == error:
                log = ""
            elif log.endswith("\n" + error):
                log = log[:-len(error) - 1]
        if log:
            print(log, file=sys.stderr)
    if not reply["ok"]:
        raise RuntimeError(reply["data"]["error"])
    return reply["data"]


def verify(connection, receipt):
    print("Envoi effectué. Vérification sur l’imprimante…", flush=True)
    end = time.monotonic() + 45
    consecutive = 0
    while True:
        remaining = end - time.monotonic()
        if remaining <= 3:
            break
        time.sleep(3)
        remaining = end - time.monotonic()
        if remaining <= 0:
            break
        try:
            if "expected" in receipt:
                data = call(dict(connection, action="verify", expected=receipt["expected"]), timeout=remaining)
                consecutive = consecutive + 1 if data.get("verified") else 0
                if consecutive >= 2:
                    if data.get("cipher_unreported") and receipt["expected"].get("wifi_sta_auth") in ("WPAPSK", "WPA2PSK"):
                        print("Le module ne précise pas le chiffrement.")
                    if not receipt["acknowledged"]:
                        sys.exit("Paramètres relus, mais l’enregistrement final n’a pas été confirmé.")
                    print("Réglages enregistrés et relus. Adresse indiquée :", data.get("ip") or "non attribuée")
                    return
            else:
                data = call(dict(connection, action="status"), timeout=remaining)
                target = receipt["interface"]
                # readOK concerne la lecture du module Wi-Fi, indisponible en Ethernet.
                if data.get("interface") == target and (
                    target != "wifi" or (data.get("readOK") and data.get("wifi_module"))
                ):
                    print("Interface active :", data["interface"])
                    return
        except subprocess.TimeoutExpired:
            break
        except RuntimeError as error:
            consecutive = 0
            if connection.get("verbose"):
                print(error, file=sys.stderr)
    sys.exit("Enregistrement non confirmé. Relisez la configuration avant de réessayer.")


def main():
    cli = parser()
    args = cli.parse_args()
    if args.usb_id is not None and not args.usb_id.strip():
        cli.error("L’identifiant USB ne peut pas être vide.")
    connection = {"mode": "usb" if args.usb else "net", "verbose": args.verbose}
    if args.list_usb or args.usb:
        devices = call({"action": "detect_usb", "verbose": args.verbose})["devices"]
        if args.list_usb:
            for device in devices:
                print(device["id"], device["name"])
            if not devices:
                print("Aucune imprimante TP85 / TP90 détectée.")
            return
        for key, pos in (("vid", 0), ("pid", 1)):
            if getattr(args, key) is not None:
                devices = [d for d in devices if int(d["pair"].split(":")[pos], 16) == getattr(args, key)]
        if args.usb_id is not None:
            devices = [d for d in devices if d["id"] == args.usb_id]
        if len(devices) != 1:
            cli.error("Aucune imprimante correspondante." if not devices else "Indiquez --usb-id parmi les identifiants de --list-usb.")
        connection["usb_id"] = devices[0]["id"]
    else:
        connection.update(ip=args.ip, port=args.port)
    if not args.cmd:
        cli.error("Précisez une commande.")
    action = {"getval": "raw_get", "setval": "raw_set", "do": "raw_do"}.get(args.cmd, args.cmd.replace("-", "_"))
    body = dict(vars(args), **connection, action=action, confirmed=True)
    if args.usb:
        body["session"] = devices[0]["session"]
    if action in ("wifi", "ap") and args.password is None:
        if action == "wifi" and args.auth == "OPEN":
            body["password"] = ""
        else:
            body["password"] = getpass.getpass("Mot de passe Wi-Fi" + (" (vide pour un point d’accès ouvert)" if action == "ap" else "") + " : ")
    result = call(body)
    if action == "switch" and result.get("pending") is False:
        print("Interface déjà active :", result["interface"])
    elif action in ("wifi", "ap", "switch"):
        verify(connection, result)
    elif action == "scan":
        for net in result["networks"]:
            print(net["ssid"], net["auth"], net["extra"], sep="\t")
        if not result["networks"]:
            print("Aucun réseau détecté.")
    elif action in ("info", "status"):
        print(json.dumps(result, indent=2, ensure_ascii=False))
    else:
        print(result.get("message", result.get("result", "")))


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as exc:
        sys.exit(str(exc))
    except (KeyboardInterrupt, EOFError):
        sys.exit("Opération interrompue.")
