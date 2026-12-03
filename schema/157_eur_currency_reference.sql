-- Canonical currency required by companies whose base currency is EUR.
INSERT INTO catalogo.monedas(codigo, nombre, decimales)
VALUES ('EUR', 'Euro', 2)
ON CONFLICT (codigo) DO NOTHING;
