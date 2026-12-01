-- =====================================================================
-- PARTE 1: WITH
-- =====================================================================

-- 1. Top 5 de países por ventas (1 CTE)
WITH VentasPais AS (
    SELECT c.country,
           SUM(od.quantityOrdered * od.priceEach) AS total_ventas
    FROM customers c
    JOIN orders o        ON o.customerNumber = c.customerNumber
    JOIN orderdetails od ON od.orderNumber   = o.orderNumber
    GROUP BY c.country
)
SELECT country, total_ventas
FROM VentasPais
ORDER BY total_ventas DESC
LIMIT 5;

-- 2. Meses de 2004 con ventas superiores al promedio mensual (2 CTEs)
WITH VentasMes AS (
    SELECT MONTH(o.orderDate) AS mes,
           SUM(od.quantityOrdered * od.priceEach) AS total
    FROM orders o
    JOIN orderdetails od ON od.orderNumber = o.orderNumber
    WHERE YEAR(o.orderDate) = 2004
    GROUP BY MONTH(o.orderDate)
),
PromedioMes AS (
    SELECT AVG(total) AS promedio
    FROM VentasMes
)
SELECT vm.mes, vm.total, pm.promedio
FROM VentasMes vm
CROSS JOIN PromedioMes pm
WHERE vm.total > pm.promedio
ORDER BY vm.mes;

-- 3. Saldo pendiente por cliente (3 CTEs)
WITH Ordenado AS (
    SELECT o.customerNumber,
           SUM(od.quantityOrdered * od.priceEach) AS total_ordenado
    FROM orders o
    JOIN orderdetails od ON od.orderNumber = o.orderNumber
    GROUP BY o.customerNumber
),
Pagado AS (
    SELECT customerNumber, SUM(amount) AS total_pagado
    FROM payments
    GROUP BY customerNumber
),
Pedidos AS (
    SELECT customerNumber, COUNT(*) AS num_pedidos
    FROM orders
    GROUP BY customerNumber
)
SELECT c.customerName,
       pe.num_pedidos,
       ord.total_ordenado,
       IFNULL(pa.total_pagado, 0)                    AS total_pagado,
       ord.total_ordenado - IFNULL(pa.total_pagado, 0) AS saldo
FROM customers c
JOIN Ordenado ord  ON ord.customerNumber = c.customerNumber
JOIN Pedidos pe    ON pe.customerNumber  = c.customerNumber
LEFT JOIN Pagado pa ON pa.customerNumber = c.customerNumber
WHERE ord.total_ordenado - IFNULL(pa.total_pagado, 0) > 0
ORDER BY saldo DESC;


-- =====================================================================
-- PARTE 2: VIEWS
-- =====================================================================

-- 4. Vista con el detalle de cada pedido
CREATE OR REPLACE VIEW vw_detalle_pedido AS
SELECT o.orderNumber,
       o.orderDate,
       c.customerName,
       p.productName,
       od.quantityOrdered,
       od.priceEach,
       od.quantityOrdered * od.priceEach AS subtotal
FROM orders o
JOIN customers c     ON c.customerNumber = o.customerNumber
JOIN orderdetails od ON od.orderNumber   = o.orderNumber
JOIN products p      ON p.productCode    = od.productCode;

-- Detalle del pedido 10100
SELECT * FROM vw_detalle_pedido WHERE orderNumber = 10100;

-- 10 clientes con mayor subtotal acumulado
SELECT customerName, SUM(subtotal) AS total_acumulado
FROM vw_detalle_pedido
GROUP BY customerName
ORDER BY total_acumulado DESC
LIMIT 10;

-- 5. Vista de ventas por oficina
CREATE OR REPLACE VIEW vw_ventas_oficina AS
SELECT ofi.officeCode,
       ofi.city,
       ofi.country,
       SUM(od.quantityOrdered * od.priceEach) AS total_ventas
FROM offices ofi
JOIN employees e     ON e.officeCode          = ofi.officeCode
JOIN customers c     ON c.salesRepEmployeeNumber = e.employeeNumber
JOIN orders o        ON o.customerNumber      = c.customerNumber
JOIN orderdetails od ON od.orderNumber        = o.orderNumber
GROUP BY ofi.officeCode, ofi.city, ofi.country;

-- Oficina con mayores ventas
SELECT *
FROM vw_ventas_oficina
ORDER BY total_ventas DESC
LIMIT 1;

-- 6. Vista de clientes que nunca han pagado
CREATE OR REPLACE VIEW vw_clientes_sin_pagos AS
SELECT c.customerNumber,
       c.customerName,
       c.country,
       c.creditLimit
FROM customers c
LEFT JOIN payments p ON p.customerNumber = c.customerNumber
WHERE p.customerNumber IS NULL;

-- Clientes sin pagos por país
SELECT country, COUNT(*) AS clientes_sin_pagos
FROM vw_clientes_sin_pagos
GROUP BY country
ORDER BY clientes_sin_pagos DESC;


-- =====================================================================
-- PARTE 3: STORED PROCEDURES
-- =====================================================================

-- 7. Pedidos de un cliente con su total
DROP PROCEDURE IF EXISTS sp_pedidos_cliente;
DELIMITER $$
CREATE PROCEDURE sp_pedidos_cliente(IN p_cliente INT)
BEGIN
    SELECT o.orderNumber,
           o.orderDate,
           o.status,
           SUM(od.quantityOrdered * od.priceEach) AS total_pedido
    FROM orders o
    JOIN orderdetails od ON od.orderNumber = o.orderNumber
    WHERE o.customerNumber = p_cliente
    GROUP BY o.orderNumber, o.orderDate, o.status
    ORDER BY o.orderDate;
END$$
DELIMITER ;

CALL sp_pedidos_cliente(103);

-- 8. Total pagado por un cliente (parámetro OUT)
DROP PROCEDURE IF EXISTS sp_total_pagado;
DELIMITER $$
CREATE PROCEDURE sp_total_pagado(IN p_cliente INT, OUT p_total DECIMAL(12,2))
BEGIN
    SELECT IFNULL(SUM(amount), 0)
    INTO p_total
    FROM payments
    WHERE customerNumber = p_cliente;
END$$
DELIMITER ;

CALL sp_total_pagado(103, @total_103);
CALL sp_total_pagado(125, @total_125);
SELECT @total_103 AS pagado_cliente_103, @total_125 AS pagado_cliente_125;

-- 9. Ajuste porcentual del límite de crédito por país
DROP PROCEDURE IF EXISTS sp_ajustar_credito;
DELIMITER $$
CREATE PROCEDURE sp_ajustar_credito(IN p_pais VARCHAR(50), IN p_porcentaje DECIMAL(5,2))
BEGIN
    UPDATE customers
    SET creditLimit = creditLimit * (1 + p_porcentaje / 100)
    WHERE country = p_pais;

    SELECT ROW_COUNT() AS clientes_actualizados;
END$$
DELIMITER ;

SET SQL_SAFE_UPDATES = 0;
START TRANSACTION;
SELECT customerNumber, customerName, creditLimit FROM customers WHERE country = 'France' LIMIT 3;
CALL sp_ajustar_credito('France', 10);
SELECT customerNumber, customerName, creditLimit FROM customers WHERE country = 'France' LIMIT 3;
ROLLBACK;


-- =====================================================================
-- PARTE 4: TRIGGERS
-- =====================================================================

-- 10. Auditoría de cambios en buyPrice
CREATE TABLE IF NOT EXISTS auditoria_precios (
    idAuditoria    INT AUTO_INCREMENT PRIMARY KEY,
    productCode    VARCHAR(15),
    precioAnterior DECIMAL(10,2),
    precioNuevo    DECIMAL(10,2),
    fechaCambio    DATETIME,
    usuario        VARCHAR(100)
);

DROP TRIGGER IF EXISTS tr_auditoria_precio;
DELIMITER $$
CREATE TRIGGER tr_auditoria_precio
AFTER UPDATE ON products
FOR EACH ROW
BEGIN
    IF NOT (NEW.buyPrice <=> OLD.buyPrice) THEN
        INSERT INTO auditoria_precios
            (productCode, precioAnterior, precioNuevo, fechaCambio, usuario)
        VALUES
            (OLD.productCode, OLD.buyPrice, NEW.buyPrice, NOW(), USER());
    END IF;
END$$
DELIMITER ;

-- Prueba
START TRANSACTION;
UPDATE products SET buyPrice = buyPrice + 5 WHERE productCode = 'S10_1678';
SELECT * FROM auditoria_precios;
ROLLBACK;

-- 11. Validación de pagos
DROP TRIGGER IF EXISTS tr_valida_pago;
DELIMITER $$
CREATE TRIGGER tr_valida_pago
BEFORE INSERT ON payments
FOR EACH ROW
BEGIN
    IF NEW.amount <= 0 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'El monto del pago debe ser mayor a cero';
    END IF;
END$$
DELIMITER ;

-- Prueba con pago inválido (debe marcar error 1644)
-- INSERT INTO payments (customerNumber, checkNumber, paymentDate, amount)
-- VALUES (103, 'TEST000001', '2024-01-15', -50);

-- Prueba con pago válido
START TRANSACTION;
INSERT INTO payments (customerNumber, checkNumber, paymentDate, amount)
VALUES (103, 'TEST000002', '2024-01-15', 1500.00);
SELECT * FROM payments WHERE checkNumber = 'TEST000002';
ROLLBACK;

-- 12. Descuento automático de stock
DROP TRIGGER IF EXISTS tr_descuenta_stock;
DELIMITER $$
CREATE TRIGGER tr_descuenta_stock
AFTER INSERT ON orderdetails
FOR EACH ROW
BEGIN
    UPDATE products
    SET quantityInStock = quantityInStock - NEW.quantityOrdered
    WHERE productCode = NEW.productCode;
END$$
DELIMITER ;

-- Prueba
START TRANSACTION;
SELECT productCode, quantityInStock FROM products WHERE productCode = 'S10_1678';  -- antes
INSERT INTO orderdetails (orderNumber, productCode, quantityOrdered, priceEach, orderLineNumber)
VALUES (10100, 'S10_1678', 5, 90.00, 5);
SELECT productCode, quantityInStock FROM products WHERE productCode = 'S10_1678';  -- después (5 menos)
ROLLBACK;


-- =====================================================================
-- PARTE 5: EVENTS
-- =====================================================================

SHOW VARIABLES LIKE 'event_scheduler';
SET GLOBAL event_scheduler = ON;

-- 13. Resumen diario de ventas
CREATE TABLE IF NOT EXISTS resumen_ventas_diario (
    fecha         DATE PRIMARY KEY,
    total_pedidos INT,
    total_ventas  DECIMAL(12,2)
);

DROP EVENT IF EXISTS ev_resumen_diario;
DELIMITER $$
CREATE EVENT ev_resumen_diario
ON SCHEDULE EVERY 1 DAY
STARTS CURRENT_DATE + INTERVAL 1 DAY + INTERVAL 1 HOUR
DO
BEGIN
    REPLACE INTO resumen_ventas_diario (fecha, total_pedidos, total_ventas)
    SELECT CURDATE() - INTERVAL 1 DAY,
           COUNT(DISTINCT o.orderNumber),
           IFNULL(SUM(od.quantityOrdered * od.priceEach), 0)
    FROM orders o
    LEFT JOIN orderdetails od ON od.orderNumber = o.orderNumber
    WHERE o.orderDate = CURDATE() - INTERVAL 1 DAY;
END$$
DELIMITER ;

-- 14. Respaldo único de customers
DROP EVENT IF EXISTS ev_respaldo_unico;
DELIMITER $$
CREATE EVENT ev_respaldo_unico
ON SCHEDULE AT CURRENT_TIMESTAMP + INTERVAL 1 HOUR
ON COMPLETION PRESERVE
DO
BEGIN
    DROP TABLE IF EXISTS customers_respaldo;
    CREATE TABLE customers_respaldo AS SELECT * FROM customers;
END$$
DELIMITER ;

-- 15. Alerta semanal de stock bajo
CREATE TABLE IF NOT EXISTS alertas_stock (
    idAlerta        INT AUTO_INCREMENT PRIMARY KEY,
    productCode     VARCHAR(15),
    productName     VARCHAR(70),
    quantityInStock SMALLINT,
    fechaAlerta     DATETIME
);

DROP EVENT IF EXISTS ev_alerta_stock;
DELIMITER $$
CREATE EVENT ev_alerta_stock
ON SCHEDULE EVERY 1 WEEK
STARTS CURRENT_TIMESTAMP + INTERVAL 1 DAY
DO
BEGIN
    INSERT INTO alertas_stock (productCode, productName, quantityInStock, fechaAlerta)
    SELECT productCode, productName, quantityInStock, NOW()
    FROM products
    WHERE quantityInStock < 500;
END$$
DELIMITER ;

-- Consultar los eventos existentes
SHOW EVENTS;
-- (o bien) SELECT event_name, status, interval_value, interval_field, starts FROM information_schema.events WHERE event_schema = DATABASE();

-- Desactivar el evento
ALTER EVENT ev_alerta_stock DISABLE;

-- Eliminar los eventos
DROP EVENT IF EXISTS ev_alerta_stock;
DROP EVENT IF EXISTS ev_respaldo_unico;
DROP EVENT IF EXISTS ev_resumen_diario;


-- =====================================================================
-- PARTE 6: CASE-WHEN-THEN
-- =====================================================================

-- 16. Categoría de productos según su margen
SELECT productCode,
       productName,
       buyPrice,
       MSRP,
       ROUND((MSRP - buyPrice) / buyPrice * 100, 1) AS margen_pct,
       CASE
           WHEN (MSRP - buyPrice) / buyPrice * 100 >= 90 THEN 'Alto'
           WHEN (MSRP - buyPrice) / buyPrice * 100 >= 70 THEN 'Medio'
           ELSE 'Bajo'
       END AS categoria
FROM products
ORDER BY margen_pct DESC;

-- 17. Velocidad de entrega de los pedidos
SELECT orderNumber,
       orderDate,
       shippedDate,
       CASE
           WHEN shippedDate IS NULL THEN 'Sin enviar'
           WHEN DATEDIFF(shippedDate, orderDate) <= 3 THEN 'Rápido'
           WHEN DATEDIFF(shippedDate, orderDate) <= 7 THEN 'Normal'
           ELSE 'Lento'
       END AS velocidad_entrega
FROM orders;

-- Conteo de pedidos por categoría
SELECT t.velocidad_entrega, COUNT(*) AS total_pedidos
FROM (
    SELECT CASE
               WHEN shippedDate IS NULL THEN 'Sin enviar'
               WHEN DATEDIFF(shippedDate, orderDate) <= 3 THEN 'Rápido'
               WHEN DATEDIFF(shippedDate, orderDate) <= 7 THEN 'Normal'
               ELSE 'Lento'
           END AS velocidad_entrega
    FROM orders
) t
GROUP BY t.velocidad_entrega
ORDER BY total_pedidos DESC;

-- 18. Clientes por nivel de crédito en cada país
SELECT country,
       SUM(CASE WHEN creditLimit >= 100000 THEN 1 ELSE 0 END)                         AS credito_alto,
       SUM(CASE WHEN creditLimit >= 50000 AND creditLimit < 100000 THEN 1 ELSE 0 END) AS credito_medio,
       SUM(CASE WHEN creditLimit < 50000 OR creditLimit IS NULL THEN 1 ELSE 0 END)    AS credito_bajo
FROM customers
GROUP BY country
ORDER BY country;


-- =====================================================================
-- PARTE 7: CURSORES
-- =====================================================================

-- 19. Descuento al MSRP de una línea de productos, producto por producto
DROP PROCEDURE IF EXISTS sp_descuento_linea;
DELIMITER $$
CREATE PROCEDURE sp_descuento_linea(
    IN  p_linea VARCHAR(50),
    IN  p_pct   DECIMAL(5,2),
    OUT p_modificados INT
)
BEGIN
    DECLARE v_fin  INT DEFAULT 0;
    DECLARE v_code VARCHAR(15);
    DECLARE v_msrp DECIMAL(10,2);

    DECLARE cur_productos CURSOR FOR
        SELECT productCode, MSRP
        FROM products
        WHERE productLine = p_linea;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_fin = 1;

    SET p_modificados = 0;

    OPEN cur_productos;
    bucle: LOOP
        FETCH cur_productos INTO v_code, v_msrp;
        IF v_fin = 1 THEN
            LEAVE bucle;
        END IF;

        UPDATE products
        SET MSRP = ROUND(v_msrp * (1 - p_pct / 100), 2)
        WHERE productCode = v_code;

        SET p_modificados = p_modificados + 1;
    END LOOP;
    CLOSE cur_productos;
END$$
DELIMITER ;

-- Prueba
START TRANSACTION;
SELECT productCode, MSRP FROM products WHERE productLine = 'Motorcycles' LIMIT 3;   -- antes
CALL sp_descuento_linea('Motorcycles', 5, @modificados);
SELECT @modificados AS productos_modificados;
SELECT productCode, MSRP FROM products WHERE productLine = 'Motorcycles' LIMIT 3;   -- después
ROLLBACK;

-- 20. Generación de clientes VIP con cursor
CREATE TABLE IF NOT EXISTS clientes_vip (
    customerNumber INT PRIMARY KEY,
    customerName   VARCHAR(50),
    totalPagado    DECIMAL(12,2),
    fechaCalculo   DATETIME
);

DROP PROCEDURE IF EXISTS sp_generar_clientes_vip;
DELIMITER $$
CREATE PROCEDURE sp_generar_clientes_vip()
BEGIN
    DECLARE v_fin    INT DEFAULT 0;
    DECLARE v_numero INT;
    DECLARE v_nombre VARCHAR(50);
    DECLARE v_total  DECIMAL(12,2);

    DECLARE cur_clientes CURSOR FOR
        SELECT customerNumber, customerName
        FROM customers;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_fin = 1;

    DELETE FROM clientes_vip;

    OPEN cur_clientes;
    bucle: LOOP
        FETCH cur_clientes INTO v_numero, v_nombre;
        IF v_fin = 1 THEN
            LEAVE bucle;
        END IF;

        SELECT IFNULL(SUM(amount), 0)
        INTO v_total
        FROM payments
        WHERE customerNumber = v_numero;

        IF v_total > 100000 THEN
            INSERT INTO clientes_vip (customerNumber, customerName, totalPagado, fechaCalculo)
            VALUES (v_numero, v_nombre, v_total, NOW());
        END IF;
    END LOOP;
    CLOSE cur_clientes;
END$$
DELIMITER ;

CALL sp_generar_clientes_vip();
SELECT * FROM clientes_vip ORDER BY totalPagado DESC;
