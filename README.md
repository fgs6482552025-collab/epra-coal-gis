# EPRA Coal Section Geodatabase Portal

Regulatory & Compliance GIS for Kenya's Energy & Petroleum Regulatory Authority (EPRA) Coal Section.

## Features
- PostGIS-backed spatial layers (EPSG:32737 → 4326)
- Upstream reserves, boreholes, coal quality
- Mid/downstream facilities, transport, imports
- Licensing, royalties, compliance, incidents, enforcement
- MapLibre GL map with dynamic layer toggles
- GeoJSON/CSV upload to PostgreSQL

## Quick start

### 1. Database
```bash
psql -U postgres -c "CREATE DATABASE epra_coal_gdb;"
psql -U postgres -d epra_coal_gdb -f epra_coal_schema.sql
