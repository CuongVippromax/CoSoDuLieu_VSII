/*
================================================================================
                    HỆ THỐNG KIỂM TRA HẠN MỨC GIAO DỊCH (HMGD)
================================================================================
Mô tả: Hệ thống quản lý hạn mức giao dịch của khách hàng, bao gồm:
       1. Danh mục HMGD - Cấu hình hạn mức và thời hạn
       2. Khách hàng - Thông tin KH, tổng giao dịch (TGD), tham chiếu HMGD
       3. Lệnh - Ghi nhận các giao dịch được duyệt

Nguyên tắc nghiệp vụ:
- Thời hạn HMGD >= Ngày đặt lệnh => PASS (còn hiệu lực)
- Thời hạn HMGD <  Ngày đặt lệnh => FAIL (hết hạn)
- TGD + Giá trị giao dịch <= Hạn mức (Giá trị) => PASS
- TGD + Giá trị giao dịch >  Hạn mức (Giá trị) => FAIL
- Cả 2 PASS => Tạo lệnh thành công (YES), cập nhật TGD
- Chỉ 1 FAIL => Hủy lệnh (NO)

Cơ chế đồng bộ: Sử dụng SELECT ... FOR UPDATE (row lock) trên khach_hang
                và FOR SHARE OF dm (shared lock) trên danh_muc_hmgd
                để tránh race condition khi cập nhật TGD.
================================================================================
*/

-- ============================================================================
-- 1. TẠO CẤU TRÚC BẢNG (DDL)
-- ============================================================================

/*
Bảng: danh_muc_hmgd (Danh mục Hạn mức Giao dịch)
Chức năng: Lưu cấu hình các mức hạn mức giao dịch và thời hạn tương ứng.
Mỗi khách hàng sẽ được gán 1 danh_muc_hmgd_id.
*/
CREATE TABLE danh_muc_hmgd (
   id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,  -- Khóa chính tự tăng
   gia_tri NUMERIC(18,2) NOT NULL CHECK (gia_tri >= 0),  -- Hạn mức giao dịch (VND), không âm
   thoi_han DATE NOT NULL                                -- Thời hạn hiệu lực của hạn mức này
);

/*
Bảng: khach_hang (Khách hàng)
Chức năng: Lưu thông tin khách hàng và trạng thái giao dịch.
- cif: Customer Information File - mã định danh duy nhất của KH (natural key)
- tgd: Tổng Giao Dịch - tổng giá trị các giao dịch đã duyệt (cập nhật khi tạo lệnh thành công)
- danh_muc_hmgd_id: FK trỏ đến danh_muc_hmgd để lấy hạn mức & thời hạn
*/
CREATE TABLE khach_hang (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,      -- Khóa chính surrogate
    ma_khach_hang VARCHAR(50) NOT NULL UNIQUE,               -- Mã KH hiển thị (business key)
    cif VARCHAR(50) NOT NULL UNIQUE,                         -- CIF - Khóa tự nhiên, duy nhất
    tgd NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (tgd >= 0),   -- Tổng giao dịch đã duyệt
    danh_muc_hmgd_id BIGINT NOT NULL,                        -- FK đến danh_muc_hmgd

    CONSTRAINT fk_khach_hang_hmgd
        FOREIGN KEY (danh_muc_hmgd_id)
            REFERENCES danh_muc_hmgd(id)
);

/*
Bảng: lenh (Lệnh giao dịch)
Chức năng: Ghi nhận các giao dịch được duyệt (YES).
- ma_lenh: Mã lệnh duy nhất (business key)
- cif: FK đến khach_hang.cif (không phải PK của khach_hang)
- gia_tri_giao_dich: Giá trị giao dịch này (> 0)
- ngay_dat_lenh: Ngày đặt lệnh (dùng để check thời hạn)
*/
CREATE TABLE lenh (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  ma_lenh VARCHAR(50) NOT NULL UNIQUE,
  cif VARCHAR(50) NOT NULL,
  gia_tri_giao_dich NUMERIC(18,2) NOT NULL
      CHECK (gia_tri_giao_dich > 0),
  ngay_dat_lenh DATE NOT NULL,

  CONSTRAINT fk_lenh_khach_hang
      FOREIGN KEY (cif)
          REFERENCES khach_hang(cif)
);

-- ============================================================================
-- 2. DỮ LIỆU MẪU (SEED DATA)
-- ============================================================================

/*
Danh mục HMGD - 3 mức cấu hình:
ID=1: Hạn mức 100M VND, hết hạn 31/12/2026 (Còn hiệu lực)
ID=2: Hạn mức 200M VND, hết hạn 31/12/2026 (Còn hiệu lực)
ID=3: Hạn mức 500M VND, hết hạn 31/12/2025 (ĐÃ HẾT HẠN - dùng test case fail thời hạn)
*/
INSERT INTO danh_muc_hmgd (gia_tri, thoi_han)
VALUES
    (100000000, '2026-12-31'),   -- HMGD mức 1: 100 triệu
    (200000000, '2026-12-31'),   -- HMGD mức 2: 200 triệu
    (500000000, '2025-12-31');   -- HMGD mức 3: 500 triệu (hết hạn 2025)

/*
Khách hàng mẫu:
- KH001/CIF001: TGD=30M, HMGD_ID=1 (hạn mức 100M, còn hạn)  -> Còn dư 70M
- KH002/CIF002: TGD=180M, HMGD_ID=2 (hạn mức 200M, còn hạn) -> Còn dư 20M
- KH003/CIF003: TGD=100M, HMGD_ID=3 (hạn mức 500M, HẾT HẠN) -> Fail thời hạn
*/
INSERT INTO khach_hang (ma_khach_hang, cif, tgd, danh_muc_hmgd_id)
VALUES
    ('KH001', 'CIF001', 30000000, 1),
    ('KH002', 'CIF002', 180000000, 2),
    ('KH003', 'CIF003', 100000000, 3);

-- ============================================================================
-- 3. STORED PROCEDURES
-- ============================================================================

/*
================================================================================
PROCEDURE 1: sp_check_thoi_han
Kiểm tra thời hạn giao dịch của khách hàng
================================================================================
Input:
  - p_cif: VARCHAR          - CIF khách hàng (PK logic của khach_hang)
  - p_ngay_dat_lenh: DATE   - Ngày đặt lệnh cần kiểm tra

Output:
  - p_ket_qua: BOOLEAN
      TRUE  = PASS (Thời hạn HMGD >= Ngày đặt lệnh) -> Còn hiệu lực
      FALSE = FAIL (Thời hạn HMGD <  Ngày đặt lệnh) -> Hết hạn
              Hoặc KH không tồn tại

Logic:
  1. JOIN khach_hang + danh_muc_hmgd để lấy thoi_han theo cif
  2. Nếu không tìm thấy KH -> FALSE
  3. So sánh: thoi_han >= ngay_dat_lenh ?
================================================================================
*/
CREATE OR REPLACE PROCEDURE sp_check_thoi_han(
    IN p_cif VARCHAR,
    IN p_ngay_dat_lenh DATE,
    OUT p_ket_qua BOOLEAN
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_thoi_han DATE;  -- Biến lưu thời hạn lấy từ danh_muc_hmgd
BEGIN
    -- Bước 1: Lấy thời hạn giao dịch của khách hàng qua FK danh_muc_hmgd_id
    -- JOIN 2 bảng để lấy trường thoi_han của HMGD mà KH đang tham chiếu
    SELECT dm.thoi_han
    INTO v_thoi_han
    FROM khach_hang kh
    JOIN danh_muc_hmgd dm ON kh.danh_muc_hmgd_id = dm.id
    WHERE kh.cif = p_cif;

    -- Bước 2: Kiểm tra khách hàng có tồn tại không (NOT FOUND = không có row match)
    IF NOT FOUND THEN
        p_ket_qua := FALSE;  -- KH không tồn tại => FAIL
        RETURN;
    END IF;

    -- Bước 3: Kiểm tra điều kiện thời hạn
    -- Quy tắc: Thời hạn HMGD >= Ngày đặt lệnh => PASS (TRUE)
    IF v_thoi_han >= p_ngay_dat_lenh THEN
        p_ket_qua := TRUE;   -- PASS: Còn trong thời hạn hiệu lực
    ELSE
        p_ket_qua := FALSE;  -- FAIL: Đã quá thời hạn
    END IF;

END;
$$;

/*
================================================================================
PROCEDURE 2: sp_check_han_muc
Kiểm tra hạn mức giao dịch của khách hàng
================================================================================
Input:
  - p_cif: VARCHAR          - CIF khách hàng
  - p_gia_tri_giao_dich: NUMERIC - Giá trị giao dịch mới muốn thực hiện

Output:
  - p_ket_qua: BOOLEAN
      TRUE  = PASS (TGD + Giá trị GD <= Hạn mức) -> Trong hạn mức
      FALSE = FAIL (TGD + Giá trị GD >  Hạn mức) -> Vượt hạn mức
              Hoặc KH không tồn tại / Giá trị GD không hợp lệ

Logic:
  1. Validate input: > 0, không NULL, tối đa 2 chữ số thập phân
  2. JOIN khach_hang + danh_muc_hmgd để lấy TGD (tgd) và Hạn mức (gia_tri)
  3. Nếu không tìm thấy KH -> FALSE
  4. So sánh: (TGD + Giá trị GD mới) <= Hạn mức ?
================================================================================
*/
--PROCEDUCE2: CHECK HẠN MỨC GIAO DỊCH
CREATE OR REPLACE PROCEDURE sp_check_han_muc(
    IN p_cif VARCHAR,
    IN p_gia_tri_giao_dich NUMERIC,
    OUT p_ket_qua BOOLEAN
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_tgd NUMERIC;       -- Tổng giao dịch hiện tại của KH (từ khach_hang.tgd)
    v_han_muc NUMERIC;   -- Hạn mức giao dịch của KH (từ danh_muc_hmgd.gia_tri)
BEGIN
    -- Bước 1: Validate giá trị giao dịch đầu vào
    -- - Không được NULL
    -- - Phải > 0
    -- - Chỉ chấp nhận tối đa 2 chữ số thập phân (so với ROUND 2 chữ số)
    IF p_gia_tri_giao_dich IS NULL
       OR p_gia_tri_giao_dich <= 0
       OR p_gia_tri_giao_dich <> ROUND(p_gia_tri_giao_dich, 2)
    THEN
        p_ket_qua := FALSE;  -- Dữ liệu không hợp lệ => FAIL
        RETURN;
    END IF;

    -- Bước 2: Lấy TGD hiện tại và Hạn mức từ DB
    -- JOIN khach_hang (lấy tgd) + danh_muc_hmgd (lấy gia_tri = hạn mức)
    SELECT
        kh.tgd,      -- Tổng giao dịch đã duyệt của KH
        dm.gia_tri   -- Hạn mức giao dịch từ danh mục HMGD
    INTO
        v_tgd,
        v_han_muc
    FROM khach_hang kh
    JOIN danh_muc_hmgd dm ON kh.danh_muc_hmgd_id = dm.id
    WHERE kh.cif = p_cif;

    -- Bước 3: Kiểm tra khách hàng tồn tại
    IF NOT FOUND THEN
        p_ket_qua := FALSE;  -- KH không tồn tại => FAIL
        RETURN;
    END IF;

    -- Bước 4: Kiểm tra điều kiện hạn mức
    -- Quy tắc: TGD + Giá trị GD mới <= Hạn mức => PASS
    --          TGD + Giá trị GD mới >  Hạn mức => FAIL
    IF v_tgd + p_gia_tri_giao_dich <= v_han_muc THEN
        p_ket_qua := TRUE;   -- PASS: Trong hạn mức cho phép
    ELSE
        p_ket_qua := FALSE;  -- FAIL: Vượt quá hạn mức
    END IF;

END;
$$;

/*
================================================================================
PROCEDURE 3: sp_tao_lenh (MAIN PROCEDURE)
Kiểm tra thời hạn + hạn mức, nếu PASS cả 2 thì tạo lệnh & cập nhật TGD
================================================================================
Input:
  - p_ma_lenh: VARCHAR        - Mã lệnh duy nhất (business key)
  - p_cif: VARCHAR            - CIF khách hàng
  - p_gia_tri_giao_dich: NUMERIC - Giá trị giao dịch
  - p_ngay_dat_lenh: DATE     - Ngày đặt lệnh

Output:
  - p_thong_bao: TEXT
      'YES - Tạo lệnh thành công'           - TH1: Cả 2 PASS
      'NO - Hết thời hạn giao dịch'         - TH2a: Fail thời hạn
      'NO - Vượt hạn mức giao dịch'         - TH2b: Fail hạn mức
      'NO - Khách hàng không tồn tại'       - KH không tìm thấy
      'NO - Dữ liệu đầu vào không hợp lệ'   - Validate thất bại
      'NO - Mã lệnh đã tồn tại'             - Trùng ma_lenh

Bảng quyết định (Decision Matrix):
┌──────────────────┬──────────────┬────────────────────────────────────┐
│ Check Thời Hạn   │ Check Hạn Mức │ Kết quả (p_thong_bao)              │
├──────────────────┼──────────────┼────────────────────────────────────┤
│ PASS (TRUE)      │ PASS (TRUE)  │ YES - Tạo lệnh, UPDATE TGD         │
│ FAIL (FALSE)     │ PASS (TRUE)  │ NO - Hết thời hạn giao dịch        │
│ PASS (TRUE)      │ FAIL (FALSE) │ NO - Vượt hạn mức giao dịch        │
│ FAIL (FALSE)     │ FAIL (FALSE) │ NO - Hết thời hạn (check trước)    │
└──────────────────┴──────────────┴────────────────────────────────────┘

Cơ chế khóa (Locking) - Quan trọng cho đồng thời:
- SELECT ... FOR UPDATE trên khach_hang: Row-level exclusive lock
  -> Ngăn chặn các transaction khác UPDATE/DELETE cùng row KH
  -> Đảm bảo tính nhất quán khi cập nhật TGD (tgd = tgd + gia_tri)

- SELECT ... FOR SHARE OF dm trên danh_muc_hmgd: Shared lock
  -> Cho phép nhiều transaction đọc cùng lúc (SELECT)
  -> Chặn transaction khác GET EXCLUSIVE LOCK (UPDATE/DELETE) trên HMGD
  -> Đảm bảo giá trị hạn mức không thay đổi trong lúc check

Thứ tự kiểm tra: Thời hạn -> Hạn mức (Fail fast: thời hạn rẻ hơn để check)
================================================================================
*/
--PROCEDUCE3: CHECK THỜI HẠN VÀ HẠN MỨC ĐỂ TẠO LỆNH
CREATE OR REPLACE PROCEDURE sp_tao_lenh(
    IN p_ma_lenh VARCHAR,
    IN p_cif VARCHAR,
    IN p_gia_tri_giao_dich NUMERIC,
    IN p_ngay_dat_lenh DATE,
    OUT p_thong_bao TEXT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_check_thoi_han BOOLEAN;  -- Kết quả check thời hạn (từ sp_check_thoi_han)
    v_check_han_muc BOOLEAN;   -- Kết quả check hạn mức (từ sp_check_han_muc)
BEGIN
    -- ================================================================
    -- BƯỚC 1: VALIDATE DỮ LIỆU ĐẦU VÀO
    -- ================================================================
    -- Kiểm tra các trường bắt buộc không NULL/empty
    -- Giá trị GD: > 0, tối đa 2 chữ số thập phân
    IF p_ma_lenh IS NULL OR TRIM(p_ma_lenh) = ''
       OR p_cif IS NULL OR TRIM(p_cif) = ''
       OR p_ngay_dat_lenh IS NULL
       OR p_gia_tri_giao_dich IS NULL
       OR p_gia_tri_giao_dich <= 0
       OR p_gia_tri_giao_dich <> ROUND(p_gia_tri_giao_dich, 2)
    THEN
        p_thong_bao := 'NO - Dữ liệu đầu vào không hợp lệ';
        RETURN;
    END IF;

    -- ================================================================
    -- BƯỚC 2: KHÓA BẢN GHI KHÁCH HÀNG (ROW-LEVEL LOCK)
    -- ================================================================
    -- SELECT ... FOR UPDATE: Đặt exclusive lock trên row khach_hang
    -- Mục đích:
    --   1. Xác nhận KH tồn tại
    --   2. Ngăn race condition khi UPDATE tgd ở Bước 7
    --   3. Đảm bảo serializable cho logic check-then-act
    PERFORM 1
    FROM khach_hang
    WHERE cif = p_cif
    FOR UPDATE;  -- ROW EXCLUSIVE LOCK

    IF NOT FOUND THEN
        p_thong_bao := 'NO - Khách hàng không tồn tại';
        RETURN;
    END IF;

    -- ================================================================
    -- BƯỚC 3: KHÓA CHIA SẺ TRÊN DANH MỤC HMGD (SHARED LOCK)
    -- ================================================================
    -- SELECT ... FOR SHARE OF dm: Đặt shared lock trên danh_muc_hmgd
    -- Mục đích:
    --   - Cho phép nhiều transaction đọc HMGD cùng lúc (SELECT)
    --   - Chặn transaction khác UPDATE/DELETE HMGD (cần EXCLUSIVE)
    --   - Đảm bảo gia_tri & thoi_han không thay đổi khi đang check
    PERFORM 1
    FROM danh_muc_hmgd dm
    JOIN khach_hang kh ON kh.danh_muc_hmgd_id = dm.id
    WHERE kh.cif = p_cif
    FOR SHARE OF dm;  -- SHARED LOCK

    -- ================================================================
    -- BƯỚC 4: GỌI PROCEDURE CHECK THỜI HẠN
    -- ================================================================
    CALL sp_check_thoi_han(
        p_cif,
        p_ngay_dat_lenh,
        v_check_thoi_han
    );

    -- Nếu FAIL thời hạn -> Dừng ngay, không check hạn mức (Fail Fast)
    IF v_check_thoi_han IS NOT TRUE THEN
        p_thong_bao := 'NO - Hết thời hạn giao dịch';
        RETURN;
    END IF;

    -- ================================================================
    -- BƯỚC 5: GỌI PROCEDURE CHECK HẠN MỨC
    -- ================================================================
    CALL sp_check_han_muc(
        p_cif,
        p_gia_tri_giao_dich,
        v_check_han_muc
    );

    -- Nếu FAIL hạn mức -> Dừng
    IF v_check_han_muc IS NOT TRUE THEN
        p_thong_bao := 'NO - Vượt hạn mức giao dịch';
        RETURN;
    END IF;

    -- ================================================================
    -- BƯỚC 6: TẠO LỆNH (INSERT VÀO BẢNG LENH)
    -- ================================================================
    -- Chỉ chạy khi CẢ 2 ĐIỀU KIỆN ĐỀU PASS
    -- ON CONFLICT DO NOTHING: Bỏ qua nếu trùng ma_lenh (UNIQUE constraint)
    INSERT INTO lenh (
        ma_lenh,
        cif,
        gia_tri_giao_dich,
        ngay_dat_lenh
    )
    VALUES (
               p_ma_lenh,
               p_cif,
               p_gia_tri_giao_dich,
               p_ngay_dat_lenh
           )
    ON CONFLICT (ma_lenh) DO NOTHING;

    -- Kiểm tra có insert thành công không (NOT FOUND = trùng ma_lenh)
    IF NOT FOUND THEN
        p_thong_bao := 'NO - Mã lệnh đã tồn tại';
        RETURN;
    END IF;

    -- ================================================================
    -- BƯỚC 7: CẬP NHẬT TỔNG GIAO DỊCH (TGD)
    -- ================================================================
    -- Chỉ cập nhật TGD khi lệnh tạo THÀNH CÔNG
    -- TGD mới = TGD cũ + Giá trị giao dịch vừa duyệt
    -- Row đã bị lock FOR UPDATE ở Bước 2 -> An toàn khỏi race condition
    UPDATE khach_hang
    SET tgd = tgd + p_gia_tri_giao_dich
    WHERE cif = p_cif;

    -- ================================================================
    -- BƯỚC 8: TRẢ KẾT QUẢ THÀNH CÔNG
    -- ================================================================
    p_thong_bao := 'YES - Tạo lệnh thành công';

END;
$$;

-- ============================================================================
-- 4. HƯỚNG DẪN TEST (TEST CASES)
-- ============================================================================
/*
================================================================================
CÁCH CHẠY TEST TRÊN POSTGRESQL
================================================================================
1. Tạo database và chạy file này để tạo schema + procedures
2. Chạy từng test case dưới đây bằng CALL procedure
3. Kiểm tra kết quả p_thong_bao và dữ liệu bảng lenh, khach_hang.tgd

================================================================================
TEST CASES - DỮ LIỆU MẪU HIỆN TẠI:
================================================================================
| CIF   | TGD_Hiện_Tại | HMGD_ID | Hạn_Mức | Thời_Hạn   | Trạng_Thái_HMGD |
|-------|--------------|---------|---------|------------|-----------------|
| CIF001| 30,000,000   | 1       | 100M    | 2026-12-31 | CÒN HIỆU LỰC    |
| CIF002| 180,000,000  | 2       | 200M    | 2026-12-31 | CÒN HIỆU LỰC    |
| CIF003| 100,000,000  | 3       | 500M    | 2025-12-31 | HẾT HẠN         |

================================================================================
TEST CASE 1: THÀNH CÔNG (YES) - CIF001, trong hạn mức & còn hạn
================================================================================
-- TGD(30M) + GD(50M) = 80M <= 100M (PASS hạn mức)
-- Thời hạn 2026-12-31 >= 2026-06-14 (PASS thời hạn)
-- Kết quả mong đợi: YES - Tạo lệnh thành công, TGD cập nhật = 80M

CALL sp_tao_lenh('LEN001', 'CIF001', 50000000, '2026-06-14');

-- Kiểm tra:
SELECT * FROM lenh WHERE ma_lenh = 'LEN001';
SELECT cif, tgd FROM khach_hang WHERE cif = 'CIF001'; -- Expect TGD = 80000000

================================================================================
TEST CASE 2: FAIL HẠN MỨC - CIF001, vượt hạn mức
================================================================================
-- TGD(30M) + GD(80M) = 110M > 100M (FAIL hạn mức)
-- Thời hạn vẫn PASS
-- Kết quả mong đợi: NO - Vượt hạn mức giao dịch, TGD không đổi

CALL sp_tao_lenh('LEN002', 'CIF001', 80000000, '2026-06-14');

-- Kiểm tra TGD vẫn = 30M (không thay đổi)
SELECT cif, tgd FROM khach_hang WHERE cif = 'CIF001';

================================================================================
TEST CASE 3: FAIL THỜI HẠN - CIF003, HMGD đã hết hạn
================================================================================
-- Thời hạn 2025-12-31 < 2026-06-14 (FAIL thời hạn)
-- Dù hạn mức 500M còn dư 400M
-- Kết quả mong đợi: NO - Hết thời hạn giao dịch

CALL sp_tao_lenh('LEN003', 'CIF003', 10000000, '2026-06-14');

================================================================================
TEST CASE 4: CẢ 2 FAIL - CIF003, hết hạn + vượt hạn mức
================================================================================
-- Thời hạn FAIL, hạn mức: TGD(100M) + GD(500M) = 600M > 500M (FAIL)
-- Kết quả: NO - Hết thời hạn giao dịch (check thời hạn trước)

CALL sp_tao_lenh('LEN004', 'CIF003', 500000000, '2026-06-14');

================================================================================
TEST CASE 5: KHÔNG TỒN TẠI - CIF999
================================================================================
CALL sp_tao_lenh('LEN005', 'CIF999', 10000000, '2026-06-14');
-- Kết quả: NO - Khách hàng không tồn tại

================================================================================
TEST CASE 6: TRÙNG MÃ LỆNH
================================================================================
-- Chạy LEN001 thành công trước, rồi chạy lại
CALL sp_tao_lenh('LEN001', 'CIF001', 10000000, '2026-06-14');
-- Kết quả: NO - Mã lệnh đã tồn tại

================================================================================
TEST CASE 7: DỮ LIỆU KHÔNG HỢP LỆ
================================================================================
-- Giá trị GD <= 0
CALL sp_tao_lenh('LEN006', 'CIF001', 0, '2026-06-14');
-- Giá trị GD > 2 chữ số thập phân
CALL sp_tao_lenh('LEN007', 'CIF001', 10000.123, '2026-06-14');
-- Thiếu tham số
CALL sp_tao_lenh('', 'CIF001', 10000000, '2026-06-14');
-- Kết quả: NO - Dữ liệu đầu vào không hợp lệ

================================================================================
TEST PROCEDURES RIÊNG LẺ (UNIT TEST)
================================================================================
-- Test sp_check_thoi_han
DO $$
DECLARE v_ket_qua BOOLEAN;
BEGIN
    CALL sp_check_thoi_han('CIF001', '2026-06-14', v_ket_qua);
    RAISE NOTICE 'CIF001 ngay 2026-06-14: %', v_ket_qua; -- Expected: TRUE

    CALL sp_check_thoi_han('CIF003', '2026-06-14', v_ket_qua);
    RAISE NOTICE 'CIF003 ngay 2026-06-14: %', v_ket_qua; -- Expected: FALSE

    CALL sp_check_thoi_han('CIF001', '2027-01-01', v_ket_qua);
    RAISE NOTICE 'CIF001 ngay 2027-01-01: %', v_ket_qua; -- Expected: FALSE (qua han)
END $$;

-- Test sp_check_han_muc
DO $$
DECLARE v_ket_qua BOOLEAN;
BEGIN
    CALL sp_check_han_muc('CIF001', 50000000, v_ket_qua);  -- 30+50=80 <= 100
    RAISE NOTICE 'CIF001 GD 50M: %', v_ket_qua; -- Expected: TRUE

    CALL sp_check_han_muc('CIF001', 80000000, v_ket_qua);  -- 30+80=110 > 100
    RAISE NOTICE 'CIF001 GD 80M: %', v_ket_qua; -- Expected: FALSE

    CALL sp_check_han_muc('CIF002', 20000000, v_ket_qua);  -- 180+20=200 <= 200
    RAISE NOTICE 'CIF002 GD 20M: %', v_ket_qua; -- Expected: TRUE (bang han muc)

    CALL sp_check_han_muc('CIF002', 20000001, v_ket_qua);  -- 180+20.000001 > 200
    RAISE NOTICE 'CIF002 GD 20.000001M: %', v_ket_qua; -- Expected: FALSE
END $$;

================================================================================
KIỂM TRA TRẠNG THÁI SAU TEST (RESET DỮ LIỆU)
================================================================================
-- Xóa lệnh test
DELETE FROM lenh WHERE ma_lenh LIKE 'LEN%';
-- Reset TGD về giá trị ban đầu
UPDATE khach_hang SET tgd = 30000000 WHERE cif = 'CIF001';
UPDATE khach_hang SET tgd = 180000000 WHERE cif = 'CIF002';
UPDATE khach_hang SET tgd = 100000000 WHERE cif = 'CIF003';
================================================================================
*/