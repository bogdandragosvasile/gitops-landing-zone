#!/usr/bin/env python3
"""Turn CRD manifests (JSON list on stdin) into kubeconform JSON schemas.

Writes <out>/<group>/<kind>_<version>.json (kind lower-case), matching
kubeconform's  -schema-location '<out>/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'.
Schemas are made strict (additionalProperties: false wherever the CRD lists
properties and does not preserve unknown fields), so typos in field names fail.
"""
import json
import os
import sys


def strict(node):
    if isinstance(node, dict):
        if node.get("type") == "object" and "properties" in node \
                and not node.get("x-kubernetes-preserve-unknown-fields") \
                and "additionalProperties" not in node:
            node["additionalProperties"] = False
        for v in node.values():
            strict(v)
    elif isinstance(node, list):
        for v in node:
            strict(v)
    return node


def main():
    out = sys.argv[1]
    crds = json.load(sys.stdin)
    n = 0
    for crd in crds:
        if not crd or crd.get("kind") != "CustomResourceDefinition":
            continue
        spec = crd["spec"]
        group, kind = spec["group"], spec["names"]["kind"].lower()
        for ver in spec.get("versions", []):
            schema = (ver.get("schema") or {}).get("openAPIV3Schema")
            if not schema:
                continue
            schema = strict(json.loads(json.dumps(schema)))
            # apiVersion/kind/metadata are always allowed.
            props = schema.setdefault("properties", {})
            props.setdefault("apiVersion", {"type": "string"})
            props.setdefault("kind", {"type": "string"})
            props.setdefault("metadata", {"type": "object"})
            d = os.path.join(out, group)
            os.makedirs(d, exist_ok=True)
            with open(os.path.join(d, f"{kind}_{ver['name']}.json"), "w") as fh:
                json.dump(schema, fh)
            n += 1
    print(f"{n} CRD schema(s) written to {out}", file=sys.stderr)


if __name__ == "__main__":
    main()
