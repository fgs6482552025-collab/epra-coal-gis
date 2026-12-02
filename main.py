import json
import math
import os
import time
from contextlib import contextmanager
from pathlib import Path
from queue import Empty, Queue
from typing import Any

import psycopg
from fastapi import FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from psycopg.rows import dict_row
from pydantic import BaseModel

# PostgreSQL / PostGIS connection settings (127.0.0.1 avoids Windows IPv6 localhost lag)
PG_CONFIG = {
    "host": os.getenv("PGHOST", "127.0.0.1"),
    "port": int(os.getenv("PGPORT", "5432")),
    "dbname": os.getenv("PGDATABASE", "epra_coal_gdb"),
    "user": os.getenv("PGUSER", "postgres"),
    "password": os.getenv("PGPASSWORD", "postgres"),
    "connect_timeout": 5,
}

BASE_DIR = Path(__file__).resolve().parent

app = FastAPI(title="EPRA Coal Section PostGIS API")

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

_CONN_POOL: Queue = Queue(maxsize=8)
_SCHEMA_CACHE: dict[str, Any] = {"ts": 0.0, "data": None}


class UploadPayload(BaseModel):
    target_table: str
    records: list[dict[str, Any]] = []


@contextmanager
def get_conn():
    conn = None
    try:
        conn = _CONN_POOL.get_nowait()
        if conn.closed:
            conn = None
    except Empty:
        conn = None

    if conn is None:
        conn = psycopg.connect(**PG_CONFIG, autocommit=True, row_factory=dict_row)

    try:
        yield conn
        if not conn.closed:
            try:
                _CONN_POOL.put_nowait(conn)
            except Exception:
                conn.close()
    except Exception:
        if not conn.closed:
            conn.close()
        raise


def get_schema_info(
    conn, force_refresh: bool = False
) -> tuple[dict[str, list[dict[str, Any]]], dict[str, dict[str, Any]]]:
    """Introspect public PostgreSQL tables and PostGIS geometry columns (cached for 30s)."""
    now = time.monotonic()
    if not force_refresh and _SCHEMA_CACHE["data"] is not None and (now - _SCHEMA_CACHE["ts"]) < 30.0:
        return _SCHEMA_CACHE["data"]

    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT table_name, column_name, data_type, is_nullable, column_default, is_identity
            FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name NOT IN ('spatial_ref_sys', 'geography_columns', 'geometry_columns')
            ORDER BY table_name, ordinal_position
            """
        )
        col_rows = cur.fetchall()

        geom_map: dict[str, dict[str, Any]] = {}
        try:
            cur.execute(
                """
                SELECT f_table_name, f_geometry_column, coord_dimension, srid, type
                FROM public.geometry_columns
                WHERE f_table_schema = 'public'
                """
            )
            for r in cur.fetchall():
                geom_map[r["f_table_name"]] = r
        except Exception:
            pass

    tables_map: dict[str, list[dict[str, Any]]] = {}
    for r in col_rows:
        tname = r["table_name"]
        tables_map.setdefault(tname, []).append(
            {
                "name": r["column_name"],
                "label": r["column_name"].replace("_", " ").title(),
                "type": r["data_type"],
                "is_nullable": r["is_nullable"],
                "column_default": r["column_default"],
                "is_identity": r["is_identity"],
            }
        )

    _SCHEMA_CACHE["data"] = (tables_map, geom_map)
    _SCHEMA_CACHE["ts"] = now
    return tables_map, geom_map


def parse_coord(val: Any) -> float | None:
    """Safely parse longitude/latitude values, stripping internal spaces and handling blank/N/A cells."""
    if val is None:
        return None
    if isinstance(val, (int, float)):
        fval = float(val)
        return fval if math.isfinite(fval) else None
    if isinstance(val, str):
        s = "".join(val.split()).replace(",", "").rstrip("°")
        if s == "" or s.lower() in {"na", "n/a", "null", "none", "-", "nan"}:
            return None
        return float(s)
    return None


def clean_field_value(val: Any, data_type: str) -> Any:
    """Sanitize CSV/GeoJSON cell values before sending to PostgreSQL."""
    if val is None:
        return None
    if isinstance(val, (dict, list)):
        return json.dumps(val)
    if isinstance(val, str):
        s = val.strip()
        if s == "" or s.lower() in {"na", "n/a", "null", "none", "-"}:
            return None
        if any(t in data_type for t in ("double", "real", "numeric", "decimal", "int", "serial")):
            s_num = "".join(s.split()).replace(",", "")
            try:
                return int(float(s_num)) if any(t in data_type for t in ("int", "serial")) else float(s_num)
            except ValueError:
                return s
        return s
    return val


# 1. Dynamic Metadata & PostGIS Layer Discovery
@app.get("/api/epra/metadata")
@app.get("/api/epra/catalog")
@app.get("/api/epra/layers")
def get_metadata():
    try:
        with get_conn() as conn:
            tables_map, geom_map = get_schema_info(conn, force_refresh=True)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"PostgreSQL connection error: {exc}")

    feature_classes = []
    tables = []
    geom_col_names = {"geom", "shape", "wkb_geometry", "geometry"}

    for pg_table, cols in tables_map.items():
        clean_fields = [
            {"name": c["name"], "label": c["label"], "type": c["type"]}
            for c in cols
            if c["name"].lower() not in geom_col_names
        ]
        display_name = "_".join(part.capitalize() for part in pg_table.split("_"))

        if pg_table in geom_map:
            g_type = (geom_map[pg_table].get("type") or "").upper()
            if "POLYGON" in g_type:
                mapped_geom = "Polygon"
            elif "LINE" in g_type:
                mapped_geom = "Polyline"
            else:
                mapped_geom = "Point"

            feature_classes.append(
                {
                    "name": display_name,
                    "pg_table": pg_table,
                    "dataset": "epra_coal_gdb",
                    "geom_type": mapped_geom,
                    "fields": clean_fields,
                }
            )
        else:
            tables.append(
                {
                    "name": display_name,
                    "pg_table": pg_table,
                    "is_attach": pg_table.endswith("__attach"),
                    "fields": clean_fields,
                }
            )

    return {"feature_classes": feature_classes, "tables": tables, "domains": {}}


# 2. Fetch Table or Spatial Feature Class Rows
@app.get("/api/epra/dataset/{table}")
def get_dataset(table: str):
    try:
        with get_conn() as conn:
            tables_map, geom_map = get_schema_info(conn)
            if table not in tables_map:
                raise HTTPException(status_code=404, detail=f"Table '{table}' not found in PostgreSQL.")

            with conn.cursor() as cur:
                if table in geom_map:
                    gc = geom_map[table]["f_geometry_column"]
                    non_geom_cols = [f'"{c["name"]}"' for c in tables_map[table] if c["name"] != gc]
                    select_prefix = f"{', '.join(non_geom_cols)}, " if non_geom_cols else ""
                    sql = f"""
                        SELECT {select_prefix}
                               CASE
                                   WHEN "{gc}" IS NULL THEN NULL
                                   WHEN ST_SRID("{gc}") = 0 THEN ST_AsGeoJSON(ST_Force2D("{gc}"))::json
                                   ELSE ST_AsGeoJSON(ST_Transform(ST_Force2D("{gc}"), 4326))::json
                               END AS geometry
                        FROM "{table}"
                    """
                    cur.execute(sql)
                else:
                    cur.execute(f'SELECT * FROM "{table}"')

                return cur.fetchall()
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


def insert_records(table: str, records: list[dict[str, Any]]) -> int:
    if not records:
        return 0

    with get_conn() as conn:
        tables_map, geom_map = get_schema_info(conn)
        if table not in tables_map:
            raise HTTPException(status_code=404, detail=f"Target table '{table}' does not exist in PostgreSQL.")

        col_meta = {c["name"]: c for c in tables_map[table]}
        lower_to_actual_col = {c["name"].lower(): c["name"] for c in tables_map[table]}

        g_info = geom_map.get(table)
        geom_col = g_info["f_geometry_column"] if g_info else None
        target_srid = g_info["srid"] if (g_info and g_info.get("srid") and g_info["srid"] > 0) else 4326
        coord_dim = g_info.get("coord_dimension", 2) if g_info else 2
        is_multi = bool(g_info and (g_info.get("type") or "").upper().startswith("MULTI"))

        auto_cols = {
            c["name"]
            for c in tables_map[table]
            if c["is_identity"] == "YES"
            or (c["column_default"] and "nextval" in str(c["column_default"]).lower())
        }

        needs_manual_oid = (
            "objectid" in col_meta
            and "objectid" not in auto_cols
            and col_meta["objectid"]["is_nullable"] == "NO"
        )

        with conn.transaction():
            with conn.cursor() as cur:
                next_oid = None
                if needs_manual_oid:
                    cur.execute(f'SELECT COALESCE(MAX("objectid"), 0) + 1 AS next_id FROM "{table}"')
                    next_oid = cur.fetchone()["next_id"]

                for idx, rec in enumerate(records, start=1):
                    cols: list[str] = []
                    placeholders: list[str] = []
                    values: list[Any] = []
                    used_cols: set[str] = set()

                    rec_lower = {str(k).lower(): v for k, v in rec.items()}

                    if needs_manual_oid and rec_lower.get("objectid") in (None, ""):
                        cols.append('"objectid"')
                        placeholders.append("%s")
                        values.append(next_oid)
                        used_cols.add("objectid")
                        next_oid += 1

                    for key, val in rec.items():
                        actual_col = lower_to_actual_col.get(str(key).lower())
                        if (
                            actual_col
                            and actual_col not in used_cols
                            and actual_col not in auto_cols
                            and actual_col != geom_col
                        ):
                            cleaned = clean_field_value(val, col_meta[actual_col]["type"].lower())
                            cols.append(f'"{actual_col}"')
                            placeholders.append("%s")
                            values.append(cleaned)
                            used_cols.add(actual_col)

                    if g_info and geom_col:
                        geojson_obj = None
                        if isinstance(rec.get("geometry"), dict) and rec["geometry"].get("type"):
                            geojson_obj = rec["geometry"]
                        elif isinstance(rec.get("coords"), list) and len(rec["coords"]) >= 3:
                            geojson_obj = {"type": "Polygon", "coordinates": [rec["coords"]]}
                        else:
                            raw_lon = rec_lower.get("longitude") if "longitude" in rec_lower else rec_lower.get("lon")
                            raw_lat = rec_lower.get("latitude") if "latitude" in rec_lower else rec_lower.get("lat")
                            try:
                                lon = parse_coord(raw_lon)
                                lat = parse_coord(raw_lat)
                            except ValueError as coord_err:
                                raise HTTPException(
                                    status_code=400,
                                    detail=f"Row {idx} has non-numeric longitude/latitude ({coord_err}).",
                                )
                            if lon is not None and lat is not None:
                                geojson_obj = {"type": "Point", "coordinates": [lon, lat]}

                        if geojson_obj:
                            geom_sql = f"ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON(%s), 4326), {target_srid})"
                            if coord_dim == 2:
                                geom_sql = f"ST_Force2D({geom_sql})"
                            elif coord_dim == 3:
                                geom_sql = f"ST_Force3D({geom_sql})"
                            if is_multi:
                                geom_sql = f"ST_Multi({geom_sql})"

                            cols.append(f'"{geom_col}"')
                            placeholders.append(geom_sql)
                            values.append(json.dumps(geojson_obj))

                    if not cols:
                        raise HTTPException(
                            status_code=400,
                            detail=f"Row {idx}: no matching columns found for table '{table}'.",
                        )

                    try:
                        sql = f'INSERT INTO "{table}" ({", ".join(cols)}) VALUES ({", ".join(placeholders)})'
                        cur.execute(sql, values)
                    except Exception as sql_err:
                        raise HTTPException(status_code=400, detail=f"Row {idx} rejected by PostgreSQL: {sql_err}")

    return len(records)


# 3. Direct PostgreSQL Write Endpoints
@app.post("/api/epra/compliance")
async def save_compliance(request: Request):
    try:
        payload = await request.json()
        insert_records("environmental_compliance_in_coal_operations", [payload])
        return {"ok": True}
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@app.post("/api/epra/incidents")
async def save_incident(request: Request):
    try:
        payload = await request.json()
        insert_records("coal_incidents_reporting", [payload])
        return {"ok": True}
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@app.post("/api/epra/imports")
async def save_import(request: Request):
    try:
        payload = await request.json()
        insert_records("coal_imports", [payload])
        return {"ok": True}
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@app.post("/api/epra/user-facilities")
async def save_user_facility(request: Request):
    try:
        payload = await request.json()
        insert_records("coal_user_facilities", [payload])
        return {"ok": True}
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@app.post("/api/epra/upload")
def upload_dataset(payload: UploadPayload):
    try:
        count = insert_records(payload.target_table, payload.records)
        return {"ok": True, "count": count}
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=400, detail=str(exc))


@app.get("/")
def serve_portal():
    for filename in ("epra_coal_app.html", "epra_coal_app_2.html"):
        target = BASE_DIR / filename
        if target.exists():
            return FileResponse(target)
    raise HTTPException(status_code=404, detail="epra_coal_app.html not found in project directory.")


app.mount("/", StaticFiles(directory=str(BASE_DIR), html=True), name="static")