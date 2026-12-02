const express = require('express');
const cors = require('cors');
const path = require('path');
const { Pool } = require('pg');

const app = express();
const PORT = process.env.PORT || 8090;

// Update these credentials to match your PostgreSQL / PostGIS instance
const pool = new Pool({
    host: process.env.PGHOST || 'localhost',
    port: Number(process.env.PGPORT || 5432),
    database: process.env.PGDATABASE || 'epra_coal_gdb',
    user: process.env.PGUSER || 'postgres',
    password: process.env.PGPASSWORD || 'postgres'
});

app.use(cors());
app.use(express.json({ limit: '200mb' }));
app.use(express.static(__dirname)); // Serves epra_coal_app_2.html and epra_coal_styles.css

// Helper: introspect public tables and PostGIS geometry columns
async function getSchemaInfo() {
    const colsRes = await pool.query(`
        SELECT table_name, column_name, data_type
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name NOT IN ('spatial_ref_sys', 'geography_columns', 'geometry_columns')
        ORDER BY table_name, ordinal_position
    `);

    let geomMap = {};
    try {
        const geomRes = await pool.query(`
            SELECT f_table_name, f_geometry_column, srid, type
            FROM public.geometry_columns
            WHERE f_table_schema = 'public'
        `);
        geomRes.rows.forEach(r => { geomMap[r.f_table_name] = r; });
    } catch (_) {}

    const tablesMap = {};
    colsRes.rows.forEach(r => {
        if (!tablesMap[r.table_name]) tablesMap[r.table_name] = [];
        tablesMap[r.table_name].push({
            name: r.column_name,
            label: r.column_name.replace(/_/g, ' ').replace(/\b\w/g, c => c.toUpperCase()),
            type: r.data_type
        });
    });

    return { tablesMap, geomMap };
}

// 1. Metadata & Layer Discovery
app.get(['/api/epra/metadata', '/api/epra/catalog', '/api/epra/layers'], async (req, res) => {
    try {
        const { tablesMap, geomMap } = await getSchemaInfo();
        const feature_classes = [];
        const tables = [];

        Object.entries(tablesMap).forEach(([pg_table, fields]) => {
            const g = geomMap[pg_table];
            const cleanFields = fields.filter(f => !['geom', 'shape', 'wkb_geometry', 'geometry'].includes(f.name));
            if (g) {
                feature_classes.push({
                    name: pg_table.replace(/(^|_)(\w)/g, (_, s, c) => (s ? '_' : '') + c.toUpperCase()),
                    pg_table,
                    dataset: 'epra_coal_gdb',
                    geom_type: g.type.includes('POLYGON') ? 'Polygon' : (g.type.includes('LINE') ? 'Polyline' : 'Point'),
                    fields: cleanFields
                });
            } else {
                tables.push({
                    name: pg_table.replace(/(^|_)(\w)/g, (_, s, c) => (s ? '_' : '') + c.toUpperCase()),
                    pg_table,
                    is_attach: pg_table.endsWith('__attach'),
                    fields: cleanFields
                });
            }
        });

        res.json({ feature_classes, tables, domains: {} });
    } catch (err) {
        res.status(500).json({ error: err.message });
    }
});

// 2. Read Table / Spatial Layer Rows
app.get('/api/epra/dataset/:table', async (req, res) => {
    try {
        const table = req.params.table;
        const { tablesMap, geomMap } = await getSchemaInfo();
        if (!tablesMap[table]) return res.status(404).json({ error: `Table '${table}' not found` });

        const g = geomMap[table];
        if (g) {
            const nonGeomCols = tablesMap[table]
                .map(c => c.name)
                .filter(c => c !== g.f_geometry_column)
                .map(c => `"${c}"`)
                .join(', ');
            const gc = `"${g.f_geometry_column}"`;
            const sql = `
                SELECT ${nonGeomCols ? nonGeomCols + ',' : ''}
                       CASE
                           WHEN ${gc} IS NULL THEN NULL
                           WHEN ST_SRID(${gc}) = 0 THEN ST_AsGeoJSON(${gc})::json
                           ELSE ST_AsGeoJSON(ST_Transform(${gc}, 4326))::json
                       END AS geometry
                FROM "${table}"
            `;
            const { rows } = await pool.query(sql);
            return res.json(rows);
        }

        const { rows } = await pool.query(`SELECT * FROM "${table}"`);
        res.json(rows);
    } catch (err) {
        res.status(500).json({ error: err.message });
    }
});

// Helper: insert records into PostgreSQL / PostGIS
async function insertRecords(table, records) {
    const { tablesMap, geomMap } = await getSchemaInfo();
    if (!tablesMap[table]) throw new Error(`Target table '${table}' does not exist in PostgreSQL.`);

    const validCols = new Set(tablesMap[table].map(c => c.name));
    const autoCols = new Set(['gid', 'objectid', 'objectid_1']);
    const g = geomMap[table];
    const targetSrid = (g && g.srid && g.srid > 0) ? g.srid : 4326;

    const client = await pool.connect();
    try {
        await client.query('BEGIN');
        for (const rec of records) {
            const cols = [];
            const placeholders = [];
            const values = [];

            Object.entries(rec).forEach(([k, v]) => {
                if (validCols.has(k) && !autoCols.has(k.toLowerCase()) && (!g || k !== g.f_geometry_column)) {
                    cols.push(`"${k}"`);
                    values.push(v === '' ? null : v);
                    placeholders.push(`$${values.length}`);
                }
            });

            if (g) {
                let geojsonObj = null;
                if (rec.geometry && rec.geometry.type) {
                    geojsonObj = rec.geometry;
                } else if (Array.isArray(rec.coords) && rec.coords.length >= 3) {
                    geojsonObj = { type: 'Polygon', coordinates: [rec.coords] };
                } else if (rec.longitude != null && rec.latitude != null && isFinite(Number(rec.longitude)) && isFinite(Number(rec.latitude))) {
                    geojsonObj = { type: 'Point', coordinates: [Number(rec.longitude), Number(rec.latitude)] };
                }

                if (geojsonObj) {
                    cols.push(`"${g.f_geometry_column}"`);
                    values.push(JSON.stringify(geojsonObj));
                    placeholders.push(`ST_Transform(ST_SetSRID(ST_GeomFromGeoJSON($${values.length}), 4326), ${targetSrid})`);
                }
            }

            if (!cols.length) throw new Error(`No matching columns found for table '${table}'.`);
            await client.query(`INSERT INTO "${table}" (${cols.join(', ')}) VALUES (${placeholders.join(', ')})`, values);
        }
        await client.query('COMMIT');
    } catch (err) {
        await client.query('ROLLBACK');
        throw err;
    } finally {
        client.release();
    }
}

// 3. Write Endpoints for Portal Forms & GeoJSON/CSV Uploader
app.post('/api/epra/compliance', async (req, res) => {
    try { await insertRecords('environmental_compliance_in_coal_operations', [req.body]); res.json({ ok: true }); }
    catch (err) { res.status(400).json({ error: err.message }); }
});

app.post('/api/epra/incidents', async (req, res) => {
    try { await insertRecords('coal_incidents_reporting', [req.body]); res.json({ ok: true }); }
    catch (err) { res.status(400).json({ error: err.message }); }
});

app.post('/api/epra/imports', async (req, res) => {
    try { await insertRecords('coal_imports', [req.body]); res.json({ ok: true }); }
    catch (err) { res.status(400).json({ error: err.message }); }
});

app.post('/api/epra/user-facilities', async (req, res) => {
    try { await insertRecords('coal_user_facilities', [req.body]); res.json({ ok: true }); }
    catch (err) { res.status(400).json({ error: err.message }); }
});

app.post('/api/epra/upload', async (req, res) => {
    try {
        const { target_table, records } = req.body;
        await insertRecords(target_table, records || []);
        res.json({ ok: true, count: (records || []).length });
    } catch (err) {
        res.status(400).json({ error: err.message });
    }
});

app.listen(PORT, () => console.log(`EPRA PostGIS API & Portal running on http://localhost:${PORT}`));