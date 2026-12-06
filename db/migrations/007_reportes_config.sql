-- =====================================================================
-- Configuracion del reporte periodico
-- Una sola fila de configuracion (id = 1).
-- dia_semana usa ISO: 1 = lunes, 7 = domingo.
-- =====================================================================

CREATE TABLE IF NOT EXISTS reportes_config (
    id                  SMALLINT    PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    email               TEXT,
    activo              BOOLEAN     NOT NULL DEFAULT FALSE,
    dia_semana          SMALLINT    NOT NULL DEFAULT 1
                        CHECK (dia_semana BETWEEN 1 AND 7),
    hora                SMALLINT    NOT NULL DEFAULT 8
                        CHECK (hora BETWEEN 0 AND 23),
    ultimo_envio_en     TIMESTAMPTZ,
    actualizado_en      TIMESTAMPTZ NOT NULL DEFAULT now(),
    actualizado_por     INTEGER     REFERENCES usuarios(id) ON DELETE SET NULL
);

INSERT INTO reportes_config (id, email, activo, dia_semana, hora)
VALUES (1, NULL, FALSE, 1, 8)
ON CONFLICT (id) DO NOTHING;

-- Estado temporal mientras un admin escribe el correo o el dia.
-- Evita mezclar esta edicion con admin_pending (proyectos).
CREATE TABLE IF NOT EXISTS reportes_pending (
    usuario_id          INTEGER     PRIMARY KEY
                        REFERENCES usuarios(id) ON DELETE CASCADE,
    campo               TEXT        NOT NULL
                        CHECK (campo IN ('email', 'dia_semana')),
    actualizado_en      TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO schema_migrations (filename)
VALUES ('007_reportes_config.sql')
ON CONFLICT (filename) DO NOTHING;
