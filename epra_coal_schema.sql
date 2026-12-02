-- ============================================================================
-- EPRA Coal Section Geodatabase Schema (epra_coal_gdb)
-- Target DBMS: PostgreSQL 15+ with PostGIS 3+
-- Native CRS:  EPSG:32737 (WGS 84 / UTM zone 37S) -> Reprojected to EPSG:4326
--              at API layer for Web GIS (MapLibre GL / Leaflet)
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS postgis;
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

CREATE SCHEMA IF NOT EXISTS epra_coal_gdb;
SET search_path TO epra_coal_gdb, public;

-- Utility trigger for updated_at timestamps
CREATE OR REPLACE FUNCTION epra_coal_gdb.set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ============================================================================
-- 0. CODED VALUE DOMAINS & METADATA CATALOG
-- ============================================================================

CREATE TABLE IF NOT EXISTS epra_coded_domains (
    domain_name     VARCHAR(80)  NOT NULL,
    code            VARCHAR(60)  NOT NULL,
    label           VARCHAR(160) NOT NULL,
    sort_order      SMALLINT     DEFAULT 0,
    PRIMARY KEY (domain_name, code)
);

INSERT INTO epra_coded_domains (domain_name, code, label, sort_order) VALUES
    ('DevelopmentStatusDomain', 'Explored',            'Explored', 1),
    ('DevelopmentStatusDomain', 'Developed',           'Developed', 2),
    ('DevelopmentStatusDomain', 'Producing',           'Producing', 3),
    ('ComplianceStatusDomain',  'Good Standing',       'Good Standing (Compliant)', 1),
    ('ComplianceStatusDomain',  'Under Review',        'Under Review', 2),
    ('ComplianceStatusDomain',  'Suspended',           'Suspended (Non-operational)', 3),
    ('ParameterDomain',         'Air Quality (PM2.5)', 'Air Quality (PM2.5, NOx, SOx)', 1),
    ('ParameterDomain',         'Water Quality (pH/PAHs)', 'Water Quality (pH, PAHs, BTEX)', 2),
    ('ParameterDomain',         'Soil Quality (BTEX)', 'Soil Quality (BTEX)', 3),
    ('IncidentTypeDomain',      'Spill',               'Spill (Spillages)', 1),
    ('IncidentTypeDomain',      'Emission Breach',     'Emission Breach', 2),
    ('IncidentTypeDomain',      'Safety Violation',    'Safety Violation', 3),
    ('IncidentTypeDomain',      'Unreported_Activity', 'Unreported Activity', 4),
    ('SeverityDomain',          'High',                'High', 1),
    ('SeverityDomain',          'Medium',              'Medium', 2),
    ('SeverityDomain',          'Low',                 'Low', 3),
    ('IncidentStatusDomain',    'Reported',            'Reported', 1),
    ('IncidentStatusDomain',    'Under Investigation', 'Under Investigation', 2),
    ('IncidentStatusDomain',    'Resolved',            'Resolved', 3),
    ('CountryDomain',           'South Africa',        'South Africa', 1),
    ('CountryDomain',           'Tanzania',            'Tanzania', 2),
    ('CountryDomain',           'Kenya',               'Kenya', 3),
    ('CountryDomain',           'Mozambique',          'Mozambique', 4),
    ('CountryDomain',           'USA',                 'USA', 5),
    ('CountryDomain',           'Others',              'Others', 6),
    ('TransportModeDomain',     'Shipping',            'Shipping', 1),
    ('TransportModeDomain',     'Rail',                'Rail', 2),
    ('TransportModeDomain',     'Truck',               'Truck', 3),
    ('TransportModeDomain',     'Multimodal',          'Multimodal', 4),
    ('Coal_FacilityTypeDomain', 'Cement',              'Cement (CM_001)', 1),
    ('Coal_FacilityTypeDomain', 'Ceramics',            'Ceramics (CR_001)', 2),
    ('Coal_FacilityTypeDomain', 'Steel',               'Steel (ST_001)', 3),
    ('Coal_FacilityTypeDomain', 'Cement&Electricity',  'Cement & Electricity', 4),
    ('Coal_FacilityTypeDomain', 'Steel/Electricity',   'Steel / Electricity', 5),
    ('Coal_FacilityTypeDomain', 'Glass',               'Glass (GL_0G1)', 6),
    ('Coal_FacilityTypeDomain', 'Sodium Silicate',     'Sodium Silicate', 7),
    ('Coal_FacilityTypeDomain', 'Salt',                'Salt (CH_0SA2)', 8),
    ('Coal_FacilityTypeDomain', 'Lime',                'Lime (CH_0L3)', 9),
    ('Coal_FacilityTypeDomain', 'Electricity',         'Electricity (010_EL)', 10),
    ('Coal_FacilityTypeDomain', 'Chemicals_CaCO3',     'Chemicals (CaCO3)', 11),
    ('PaymentStatusDomain',     'Paid',                'Paid', 1),
    ('PaymentStatusDomain',     'Pending',             'Pending', 2),
    ('PaymentStatusDomain',     'Overdue',             'Overdue', 3)
ON CONFLICT DO NOTHING;

-- ============================================================================
-- 1. MASTER ENTITIES, LICENSING & ROYALTIES (Referenced by Upstream & Mid/Down)
-- ============================================================================

CREATE TABLE IF NOT EXISTS coal_entities (
    entity_id           VARCHAR(40)  PRIMARY KEY,
    entity_name         VARCHAR(180) NOT NULL,
    entity_type         VARCHAR(60)  NOT NULL,  -- Miner, Importer, Transporter, Storage, Processor, User
    registration_no     VARCHAR(80),
    kra_pin             VARCHAR(40),
    county              VARCHAR(80),
    contact_email       VARCHAR(120),
    contact_phone       VARCHAR(40),
    compliance_status   VARCHAR(30)  DEFAULT 'Good Standing'
        CHECK (compliance_status IN ('Good Standing', 'Under Review', 'Suspended')),
    created_at          TIMESTAMPTZ  DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS mid_downstream_coal_licencesandpermits (
    permit_id           VARCHAR(40)  PRIMARY KEY,
    entity_id           VARCHAR(40)  NOT NULL REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    permit_type         VARCHAR(100) NOT NULL,
    associated_asset_id VARCHAR(40),
    issue_date          DATE         NOT NULL,
    expiry_date         DATE         NOT NULL,
    status              VARCHAR(30)  DEFAULT 'Good Standing'
        CHECK (status IN ('Good Standing', 'Under Review', 'Suspended', 'Expired')),
    created_at          TIMESTAMPTZ  DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS royalty_and_tax_payments (
    payment_id          VARCHAR(40)   PRIMARY KEY,
    entity_id           VARCHAR(40)   NOT NULL REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    payment_type        VARCHAR(80)   NOT NULL, -- Royalty, Import Levy, Licence Fee, Environmental Bond
    amount_due_ksh      NUMERIC(16,2) NOT NULL CHECK (amount_due_ksh >= 0),
    amount_paid_ksh     NUMERIC(16,2) DEFAULT 0 CHECK (amount_paid_ksh >= 0),
    due_date            DATE          NOT NULL,
    payment_date        DATE,
    payment_status      VARCHAR(20)   NOT NULL DEFAULT 'Pending'
        CHECK (payment_status IN ('Paid', 'Pending', 'Overdue')),
    created_at          TIMESTAMPTZ   DEFAULT NOW(),
    updated_at          TIMESTAMPTZ   DEFAULT NOW()
);

-- ============================================================================
-- 2. FEATURE DATASET: Upstream_Coal
--    Includes: Coal_Blocks, Coal_Deposits, Coal_Mines, Boreholes,
--              Coal_Quality, Reclamation_Plans
-- ============================================================================

-- 2.1 Coal_Blocks (Polygon — Exploration / Concession Blocks, e.g., Mui Basin Blocks A–D)
CREATE TABLE IF NOT EXISTS coal_blocks (
    block_id            VARCHAR(40)  PRIMARY KEY,
    block_name          VARCHAR(140) NOT NULL,
    basin_name          VARCHAR(120),
    county              VARCHAR(80),
    operator_entity_id  VARCHAR(40)  REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    area_sq_km          NUMERIC(12,3),
    concession_status   VARCHAR(40)  DEFAULT 'Explored'
        CHECK (concession_status IN ('Explored', 'Developed', 'Producing', 'Relinquished')),
    licence_number      VARCHAR(60),
    geom                GEOMETRY(MultiPolygon, 32737),
    created_at          TIMESTAMPTZ  DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_blocks_geom ON coal_blocks USING GIST (geom);

-- 2.2 Coal_Deposits (Polygon — Delineated Coal Seam Deposits within Blocks)
CREATE TABLE IF NOT EXISTS coal_deposits (
    deposit_id              VARCHAR(40)   PRIMARY KEY,
    deposit_name            VARCHAR(160)  NOT NULL,
    block_id                VARCHAR(40)   NOT NULL REFERENCES coal_blocks(block_id) ON UPDATE CASCADE,
    coal_type               VARCHAR(60)   NOT NULL, -- Bituminous, Sub-Bituminous, Lignite, Anthracite
    estimated_reserves_tons NUMERIC(16,2) CHECK (estimated_reserves_tons >= 0),
    depth_in_meters         NUMERIC(8,2)  CHECK (depth_in_meters >= 0),
    quality_grade           VARCHAR(60),
    mining_method           VARCHAR(60),            -- Open-Cast, Underground, Hybrid
    development_status      VARCHAR(30)   NOT NULL DEFAULT 'Explored'
        CHECK (development_status IN ('Explored', 'Developed', 'Producing')),
    geom                    GEOMETRY(MultiPolygon, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_deposits_geom  ON coal_deposits USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_coal_deposits_block ON coal_deposits (block_id);

-- 2.3 Coal_Mines (Point — Active, Planned, or Reclaimed Mine Sites)
CREATE TABLE IF NOT EXISTS coal_mines (
    mine_id                 VARCHAR(40)   PRIMARY KEY,
    site_id                 VARCHAR(40)   UNIQUE,
    mine_name               VARCHAR(160)  NOT NULL,
    block_id                VARCHAR(40)   REFERENCES coal_blocks(block_id) ON UPDATE CASCADE,
    deposit_id              VARCHAR(40)   REFERENCES coal_deposits(deposit_id) ON UPDATE CASCADE,
    entity_id               VARCHAR(40)   REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    mining_method           VARCHAR(60),            -- Open-Cast, Underground
    annual_production_tons  NUMERIC(14,2) DEFAULT 0 CHECK (annual_production_tons >= 0),
    mine_status             VARCHAR(40)   NOT NULL DEFAULT 'Explored'
        CHECK (mine_status IN ('Explored', 'Developed', 'Producing', 'Care & Maintenance', 'Reclaimed')),
    commissioning_date      DATE,
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_mines_geom    ON coal_mines USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_coal_mines_block   ON coal_mines (block_id);
CREATE INDEX IF NOT EXISTS idx_coal_mines_deposit ON coal_mines (deposit_id);

-- 2.4 Boreholes / Coal Wells (Point — Exploration & Production Boreholes)
CREATE TABLE IF NOT EXISTS boreholes (
    well_id                 VARCHAR(40)  PRIMARY KEY,
    name                    VARCHAR(120) NOT NULL,
    block_id                VARCHAR(40)  REFERENCES coal_blocks(block_id) ON UPDATE CASCADE,
    deposit_id              VARCHAR(40)  REFERENCES coal_deposits(deposit_id) ON UPDATE CASCADE,
    depth_metres            NUMERIC(8,2) CHECK (depth_metres >= 0),
    seam_thickness_m        NUMERIC(6,2),
    elevation_m             NUMERIC(8,2),
    drilling_date           DATE,
    status                  VARCHAR(40)  DEFAULT 'Logged',
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ  DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_boreholes_geom  ON boreholes USING GIST (geom);
CREATE INDEX IF NOT EXISTS idx_boreholes_block ON boreholes (block_id);

-- 2.5 Coal_Quality (Attribute Table — Proximate & Ultimate Analysis)
CREATE TABLE IF NOT EXISTS coal_quality (
    quality_id                  VARCHAR(40)  PRIMARY KEY,
    block_id                    VARCHAR(40)  REFERENCES coal_blocks(block_id) ON UPDATE CASCADE,
    well_id                     VARCHAR(40)  REFERENCES boreholes(well_id) ON UPDATE CASCADE,
    ash_content_percent         NUMERIC(5,2) CHECK (ash_content_percent BETWEEN 0 AND 100),
    sulfur_content_percent      NUMERIC(5,2) CHECK (sulfur_content_percent BETWEEN 0 AND 100),
    moisture_content_percent    NUMERIC(5,2) CHECK (moisture_content_percent BETWEEN 0 AND 100),
    calorific_value_kcal_per_kg NUMERIC(8,2) CHECK (calorific_value_kcal_per_kg >= 0),
    analysis_date               DATE         NOT NULL,
    lab_reference               VARCHAR(120),
    created_at                  TIMESTAMPTZ  DEFAULT NOW(),
    updated_at                  TIMESTAMPTZ  DEFAULT NOW()
);

-- 2.6 Reclamation_Plans (Attribute Table — Mine Closure & Rehabilitation Bonds)
CREATE TABLE IF NOT EXISTS reclamation_plans (
    reclamation_id              VARCHAR(40)   PRIMARY KEY,
    site_id                     VARCHAR(40)   REFERENCES coal_mines(site_id) ON UPDATE CASCADE,
    plan_status                 VARCHAR(40)   NOT NULL, -- Approved, Under Review, Active, Completed
    reclamation_bond_amount     NUMERIC(16,2) CHECK (reclamation_bond_amount >= 0),
    bond_held_by                VARCHAR(140),
    planned_completion_date     DATE,
    land_use_post_reclamation   VARCHAR(140),
    created_at                  TIMESTAMPTZ   DEFAULT NOW(),
    updated_at                  TIMESTAMPTZ   DEFAULT NOW()
);

-- ============================================================================
-- 3. FEATURE DATASET: Mid_Downstream_Coal (Statutory Categories a–h)
-- ============================================================================

-- 3.1 Ports_of_Entry (Point)
CREATE TABLE IF NOT EXISTS ports_of_entry (
    port_id                 VARCHAR(40)   PRIMARY KEY,
    port_name               VARCHAR(140)  NOT NULL,
    county                  VARCHAR(80),
    handling_capacity_tpy   NUMERIC(14,2),
    status                  VARCHAR(40)   DEFAULT 'Operational',
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_ports_of_entry_geom ON ports_of_entry USING GIST (geom);

-- 3.2 (c) Coal_Storage_Facilities (Point)
CREATE TABLE IF NOT EXISTS coal_storage_facilities (
    storage_facility_id     VARCHAR(40)   PRIMARY KEY,
    entity_id               VARCHAR(40)   REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    entity_name             VARCHAR(160)  NOT NULL,
    type                    VARCHAR(80),            -- Covered Silo, Open Yard, Port Depot
    total_capacity_tons     NUMERIC(14,2) CHECK (total_capacity_tons >= 0),
    current_inventory_tons  NUMERIC(14,2) DEFAULT 0 CHECK (current_inventory_tons >= 0),
    dust_suppression_system VARCHAR(100),
    fire_prevention_system  VARCHAR(100),
    status                  VARCHAR(40)   DEFAULT 'Operational',
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_storage_geom ON coal_storage_facilities USING GIST (geom);

-- 3.3 (d) Coal_Processing_Facilities (Point)
CREATE TABLE IF NOT EXISTS coal_processing_facilities (
    processing_id           VARCHAR(40)   PRIMARY KEY,
    facility_name           VARCHAR(160)  NOT NULL,
    entity_id               VARCHAR(40)   REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    operator_name           VARCHAR(160),
    process_type            VARCHAR(100),           -- Washing, Briquetting, Crushing, Blending
    installed_capacity_tpy  NUMERIC(14,2) CHECK (installed_capacity_tpy >= 0),
    status                  VARCHAR(40)   DEFAULT 'Operational',
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_processing_geom ON coal_processing_facilities USING GIST (geom);

-- 3.4 (e) Coal_User_Facilities (Point)
CREATE TABLE IF NOT EXISTS coal_user_facilities (
    facility_id                     VARCHAR(40)   PRIMARY KEY,
    facility_name                   VARCHAR(180)  NOT NULL,
    facility_type                   VARCHAR(60)   NOT NULL,
    entity_id                       VARCHAR(40)   REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    capacity_tons_per_year          NUMERIC(14,2) CHECK (capacity_tons_per_year >= 0),
    coal_consumption_tons_per_year  NUMERIC(14,2) CHECK (coal_consumption_tons_per_year >= 0),
    fuel_mix                        VARCHAR(120),
    coal_technology                 VARCHAR(120),
    emission_control                VARCHAR(140),
    last_inspection_date            DATE,
    latitude                        NUMERIC(10,6),
    longitude                       NUMERIC(10,6),
    geom                            GEOMETRY(Point, 32737),
    created_at                      TIMESTAMPTZ   DEFAULT NOW(),
    updated_at                      TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_user_facs_geom ON coal_user_facilities USING GIST (geom);

-- 3.5 Coal_Waste_Storage_Facilities (Point)
CREATE TABLE IF NOT EXISTS coal_waste_storage_facilities (
    waste_facility_id       VARCHAR(40)   PRIMARY KEY,
    facility_name           VARCHAR(160),
    entity_id               VARCHAR(40)   REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    waste_type              VARCHAR(80),            -- Fly Ash, Bottom Ash, Tailings, Slurry
    capacity_tons           NUMERIC(14,2) CHECK (capacity_tons >= 0),
    status                  VARCHAR(40)   DEFAULT 'Operational',
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_waste_geom ON coal_waste_storage_facilities USING GIST (geom);

-- 3.6 (b) Coal_Transportation_Routes (MultiLineString)
CREATE TABLE IF NOT EXISTS coal_transportation_routes (
    route_id                VARCHAR(40)   PRIMARY KEY,
    route_name              VARCHAR(160)  NOT NULL,
    origin_name             VARCHAR(120),
    destination_name        VARCHAR(120),
    transport_mode          VARCHAR(40)
        CHECK (transport_mode IN ('Shipping', 'Rail', 'Truck', 'Multimodal')),
    distance_km             NUMERIC(10,2) CHECK (distance_km >= 0),
    annual_volume_tons      NUMERIC(14,2) CHECK (annual_volume_tons >= 0),
    route_status            VARCHAR(40)   DEFAULT 'Operational',
    geom                    GEOMETRY(MultiLineString, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_routes_geom ON coal_transportation_routes USING GIST (geom);

-- 3.7 Truck_Drivers / Fleet Tracking (Point)
CREATE TABLE IF NOT EXISTS truck_drivers (
    driver_id               VARCHAR(40)  PRIMARY KEY,
    driver_name             VARCHAR(140) NOT NULL,
    entity_id               VARCHAR(40)  REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    vehicle_reg             VARCHAR(40),
    licence_number          VARCHAR(60),
    status                  VARCHAR(40)  DEFAULT 'Active',
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ  DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_truck_drivers_geom ON truck_drivers USING GIST (geom);

-- 3.8 (a) Coal_Imports (Attribute Table)
CREATE TABLE IF NOT EXISTS coal_imports (
    import_id               VARCHAR(40)   PRIMARY KEY,
    entity_id               VARCHAR(40)   REFERENCES coal_entities(entity_id) ON UPDATE CASCADE,
    country_of_origin       VARCHAR(60)   NOT NULL,
    port_of_entry           VARCHAR(120)  NOT NULL,
    quantity_tons           NUMERIC(14,2) NOT NULL CHECK (quantity_tons >= 0),
    transport_mode          VARCHAR(40)
        CHECK (transport_mode IN ('Shipping', 'Rail', 'Truck', 'Multimodal')),
    destination_facility_id VARCHAR(40)   REFERENCES coal_user_facilities(facility_id) ON UPDATE CASCADE,
    import_date             DATE          DEFAULT CURRENT_DATE,
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);

-- 3.9 (f) Coal_Quantities_Ledger (Attribute Table)
CREATE TABLE IF NOT EXISTS coal_quantities_ledger (
    ledger_id               SERIAL        PRIMARY KEY,
    reporting_period_start  DATE          NOT NULL,
    reporting_period_end    DATE          NOT NULL,
    utilisation_facility_id VARCHAR(40)   REFERENCES coal_user_facilities(facility_id) ON UPDATE CASCADE,
    storage_facility_id     VARCHAR(40)   REFERENCES coal_storage_facilities(storage_facility_id) ON UPDATE CASCADE,
    opening_stock_tons      NUMERIC(14,2) DEFAULT 0,
    quantity_received_tons  NUMERIC(14,2) DEFAULT 0,
    quantity_consumed_tons  NUMERIC(14,2) DEFAULT 0,
    closing_stock_tons      NUMERIC(14,2) DEFAULT 0,
    verification_status     VARCHAR(40)   DEFAULT 'Submitted',
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);

-- 3.10 Transport_Orders (Attribute Table)
CREATE TABLE IF NOT EXISTS transport_orders (
    order_number                VARCHAR(40)   PRIMARY KEY,
    source_terminal_id          VARCHAR(40)   NOT NULL,
    destination_sales_point_id  VARCHAR(40)   NOT NULL,
    product_type                VARCHAR(80),
    ordered_volume              NUMERIC(14,2) CHECK (ordered_volume >= 0),
    status                      VARCHAR(40)   DEFAULT 'Scheduled',
    priority                    VARCHAR(20)   DEFAULT 'Normal',
    created_at                  TIMESTAMPTZ   DEFAULT NOW(),
    updated_at                  TIMESTAMPTZ   DEFAULT NOW()
);

-- 3.11 (h) OHS_Performance_Incidents (Attribute Table)
CREATE TABLE IF NOT EXISTS ohs_performance_incidents (
    ohs_record_id           VARCHAR(40)  PRIMARY KEY,
    asset_type              VARCHAR(60)  NOT NULL,
    asset_id                VARCHAR(40)  NOT NULL,
    record_type             VARCHAR(80)  NOT NULL, -- Audit, LTI Report, Near Miss
    lost_time_injuries      INTEGER      DEFAULT 0 CHECK (lost_time_injuries >= 0),
    fatalities              INTEGER      DEFAULT 0 CHECK (fatalities >= 0),
    ppe_compliance_pct      NUMERIC(5,2) CHECK (ppe_compliance_pct BETWEEN 0 AND 100),
    resolution_status       VARCHAR(40)  DEFAULT 'Open',
    record_date             DATE         DEFAULT CURRENT_DATE,
    created_at              TIMESTAMPTZ  DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  DEFAULT NOW()
);

-- ============================================================================
-- 4. FEATURE DATASET: Compliance_Incidents_Enforcement
-- ============================================================================

-- 4.1 Environmental_Monitoring (Point)
CREATE TABLE IF NOT EXISTS environmental_monitoring (
    monitor_id              VARCHAR(40)   PRIMARY KEY,
    site_id                 VARCHAR(40),
    parameter               VARCHAR(80)   NOT NULL,
    reading_value           NUMERIC(12,4),
    unit                    VARCHAR(30),
    monitoring_date         DATE          NOT NULL,
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_env_monitoring_geom ON environmental_monitoring USING GIST (geom);

-- 4.2 Environmental_Compliance_in_Coal_Operations (Attribute Table)
CREATE TABLE IF NOT EXISTS environmental_compliance_in_coal_operations (
    compliance_id           VARCHAR(40)   PRIMARY KEY,
    site_id                 VARCHAR(40)   NOT NULL,
    parameter               VARCHAR(80)   NOT NULL,
    actual_value            NUMERIC(12,4) NOT NULL,
    regulatory_limit        NUMERIC(12,4) NOT NULL,
    compliance_status       VARCHAR(30)   NOT NULL DEFAULT 'Good Standing'
        CHECK (compliance_status IN ('Good Standing', 'Under Review', 'Suspended')),
    inspection_date         DATE          NOT NULL,
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);

-- 4.3 Coal_Incidents_Reporting (Point)
CREATE TABLE IF NOT EXISTS coal_incidents_reporting (
    incident_id             VARCHAR(40)  PRIMARY KEY,
    site_id                 VARCHAR(40),
    facility_id             VARCHAR(40),
    incident_type           VARCHAR(60)  NOT NULL
        CHECK (incident_type IN ('Spill', 'Emission Breach', 'Safety Violation', 'Unreported_Activity')),
    incident_date           DATE         NOT NULL,
    severity                VARCHAR(20)  NOT NULL
        CHECK (severity IN ('High', 'Medium', 'Low')),
    status                  VARCHAR(30)  NOT NULL DEFAULT 'Reported'
        CHECK (status IN ('Reported', 'Under Investigation', 'Resolved')),
    injuries                INTEGER      DEFAULT 0 CHECK (injuries >= 0),
    fatalities              INTEGER      DEFAULT 0 CHECK (fatalities >= 0),
    description             TEXT,
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ  DEFAULT NOW(),
    updated_at              TIMESTAMPTZ  DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_incidents_geom ON coal_incidents_reporting USING GIST (geom);

-- 4.4 Coal_Enforcement (Point)
CREATE TABLE IF NOT EXISTS coal_enforcement (
    action_id               VARCHAR(40)   PRIMARY KEY,
    incident_id             VARCHAR(40)   REFERENCES coal_incidents_reporting(incident_id) ON UPDATE CASCADE,
    action_type             VARCHAR(80)   NOT NULL, -- Fine, Suspension Notice, Improvement Order, Closure
    action_date             DATE          NOT NULL,
    fine_amount             NUMERIC(16,2) DEFAULT 0 CHECK (fine_amount >= 0),
    resolution_deadline     DATE,
    status                  VARCHAR(40)   DEFAULT 'Open',
    latitude                NUMERIC(10,6),
    longitude               NUMERIC(10,6),
    geom                    GEOMETRY(Point, 32737),
    created_at              TIMESTAMPTZ   DEFAULT NOW(),
    updated_at              TIMESTAMPTZ   DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_coal_enforcement_geom ON coal_enforcement USING GIST (geom);

-- ============================================================================
-- 5. DYNAMIC PORTAL LAYER CATALOG (Feeds /api/epra/metadata)
-- ============================================================================

CREATE TABLE IF NOT EXISTS epra_layer_catalog (
    pg_table        VARCHAR(80)  PRIMARY KEY,
    display_name    VARCHAR(120) NOT NULL,
    dataset         VARCHAR(80)  NOT NULL,
    geom_type       VARCHAR(30),            -- NULL for non-spatial attribute tables
    sort_order      SMALLINT     DEFAULT 0,
    is_active       BOOLEAN      DEFAULT TRUE
);

INSERT INTO epra_layer_catalog (pg_table, display_name, dataset, geom_type, sort_order) VALUES
    -- Upstream_Coal (Blocks, Deposits, Mines, Boreholes)
    ('coal_blocks',                      'Coal Blocks',                 'Upstream_Coal',                    'MultiPolygon',    1),
    ('coal_deposits',                    'Coal Deposits',               'Upstream_Coal',                    'MultiPolygon',    2),
    ('coal_mines',                       'Coal Mines',                  'Upstream_Coal',                    'Point',           3),
    ('boreholes',                        'Coal Boreholes / Wells',      'Upstream_Coal',                    'Point',           4),
    -- Mid_Downstream_Coal
    ('coal_user_facilities',             'Coal User Facilities',        'Mid_Downstream_Coal',              'Point',          10),
    ('coal_storage_facilities',          'Coal Storage Facilities',     'Mid_Downstream_Coal',              'Point',          11),
    ('coal_processing_facilities',       'Coal Processing Facilities',  'Mid_Downstream_Coal',              'Point',          12),
    ('coal_waste_storage_facilities',    'Coal Waste Facilities',       'Mid_Downstream_Coal',              'Point',          13),
    ('ports_of_entry',                   'Ports of Entry',              'Mid_Downstream_Coal',              'Point',          14),
    ('coal_transportation_routes',       'Transportation Routes',       'Mid_Downstream_Coal',              'MultiLineString',15),
    ('truck_drivers',                    'Truck Drivers',               'Mid_Downstream_Coal',              'Point',          16),
    -- Compliance_Incidents_Enforcement
    ('environmental_monitoring',         'Environmental Monitoring',    'Compliance_Incidents_Enforcement', 'Point',          20),
    ('coal_incidents_reporting',         'Coal Incidents',              'Compliance_Incidents_Enforcement', 'Point',          21),
    ('coal_enforcement',                 'Enforcement Actions',         'Compliance_Incidents_Enforcement', 'Point',          22),
    -- Non-Spatial Regulatory & Attribute Tables
    ('coal_entities',                    'Coal Entities',               'Entities_Licensing_Royalties',     NULL,             30),
    ('mid_downstream_coal_licencesandpermits', 'Licences & Permits',    'Entities_Licensing_Royalties',     NULL,             31),
    ('royalty_and_tax_payments',         'Royalty & Tax Payments',      'Entities_Licensing_Royalties',     NULL,             32),
    ('coal_quality',                     'Coal Quality Analysis',       'Upstream_Coal',                    NULL,             33),
    ('reclamation_plans',                'Reclamation Plans & Bonds',   'Upstream_Coal',                    NULL,             34),
    ('coal_imports',                     'Coal Imports',                'Mid_Downstream_Coal',              NULL,             35),
    ('coal_quantities_ledger',           'Coal Quantities Ledger',      'Mid_Downstream_Coal',              NULL,             36),
    ('transport_orders',                 'Transport Orders',            'Mid_Downstream_Coal',              NULL,             37),
    ('ohs_performance_incidents',        'OHS Performance & Incidents', 'Mid_Downstream_Coal',              NULL,             38),
    ('environmental_compliance_in_coal_operations', 'Environmental Compliance', 'Compliance_Incidents_Enforcement', NULL, 39)
ON CONFLICT (pg_table) DO UPDATE SET
    display_name = EXCLUDED.display_name,
    dataset      = EXCLUDED.dataset,
    geom_type    = EXCLUDED.geom_type,
    sort_order   = EXCLUDED.sort_order;
