SET LOCAL check_function_bodies = false;
--
-- Name: write_transaction_audit(text, uuid, text, text, text, jsonb, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.write_transaction_audit(p_record_type text, p_record_id uuid, p_action text, p_entity text, p_summary text, p_old_values jsonb DEFAULT NULL::jsonb, p_new_values jsonb DEFAULT NULL::jsonb) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
DECLARE
  v_user_id UUID;
  v_user_email TEXT;
  v_user_roles TEXT[];
BEGIN
  v_user_id := auth.uid();
  SELECT email INTO v_user_email FROM auth.users WHERE id = v_user_id;
  SELECT ARRAY_AGG(role) INTO v_user_roles FROM auth.user_roles WHERE user_id = v_user_id;

  INSERT INTO public.transaction_audit_log(
    record_type,
    record_id,
    action,
    entity,
    summary,
    old_values,
    new_values,
    actor_id,
    actor_email,
    actor_roles
  ) VALUES (
    p_record_type,
    p_record_id,
    p_action,
    p_entity,
    p_summary,
    p_old_values,
    p_new_values,
    v_user_id,
    v_user_email,
    v_user_roles
  );
END;
$$;




--
-- Name: active_unload_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_unload_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    dried_plant_batch_id uuid NOT NULL,
    dryer_id uuid NOT NULL,
    status text DEFAULT 'transfer_pending'::text NOT NULL,
    unload_quantity numeric(12,3) DEFAULT 0 NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT active_unload_batches_status_check CHECK ((status = ANY (ARRAY['transfer_pending'::text, 'completed'::text])))
);


--
-- Name: active_unload_destinations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_unload_destinations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    active_unload_batch_id uuid NOT NULL,
    target_silo_id uuid NOT NULL,
    quantity numeric(12,3) DEFAULT 0 NOT NULL,
    lot_number text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: analysis_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.analysis_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    drying_session_id text,
    stage text NOT NULL,
    broken numeric,
    rice numeric,
    remaining numeric,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_by uuid,
    moisture numeric,
    discolour_grain numeric,
    plant_batch_id uuid,
    dried_plant_batch_id uuid,
    analysis_scope text DEFAULT 'individual'::text NOT NULL,
    analysis_group_key text,
    pending_load_key text,
    processing_load_id uuid,
    output_batch_id uuid,
    CONSTRAINT analysis_records_scope_check CHECK ((analysis_scope = ANY (ARRAY['individual'::text, 'combined'::text]))),
    CONSTRAINT check_broken CHECK (((broken IS NULL) OR ((broken >= (0)::numeric) AND (broken <= (100)::numeric)))),
    CONSTRAINT check_discolour_grain CHECK (((discolour_grain IS NULL) OR ((discolour_grain >= (0)::numeric) AND (discolour_grain <= (100)::numeric)))),
    CONSTRAINT check_moisture CHECK (((moisture IS NULL) OR ((moisture >= (0)::numeric) AND (moisture <= (100)::numeric)))),
    CONSTRAINT check_remaining CHECK (((remaining IS NULL) OR ((remaining >= (0)::numeric) AND (remaining <= (100)::numeric)))),
    CONSTRAINT check_rice CHECK (((rice IS NULL) OR ((rice >= (0)::numeric) AND (rice <= (100)::numeric)))),
    CONSTRAINT check_stage CHECK ((stage = ANY (ARRAY['before'::text, 'during'::text, 'after'::text])))
);


--
-- Name: batch_audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.batch_audit_log (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid,
    actor_id uuid,
    actor_email text,
    actor_roles text,
    action text NOT NULL,
    entity text NOT NULL,
    summary text,
    details jsonb,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: paddy_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.paddy_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_number text NOT NULL,
    owner_type public.owner_type NOT NULL,
    owner_name text NOT NULL,
    govt_agency_id uuid,
    variety text,
    net_quantity_qtl numeric(12,3) NOT NULL,
    remaining_qtl numeric(12,3) NOT NULL,
    moisture_pct numeric(5,2),
    storage_choice public.storage_choice NOT NULL,
    location text,
    status public.batch_status DEFAULT 'available'::public.batch_status NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    storage_image_url text,
    production_request_date timestamp without time zone,
    production_request_by uuid,
    production_request_quantity numeric,
    owner_party_id uuid,
    production_request_remaining numeric(12,3) DEFAULT 0 NOT NULL,
    total_issued_qty numeric(12,3) DEFAULT 0 NOT NULL,
    total_used_qty numeric(12,3) DEFAULT 0 NOT NULL,
    deduction_pct numeric(5,2) DEFAULT 0,
    process text,
    bag_size text
);


--
-- Name: COLUMN paddy_batches.net_quantity_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.paddy_batches.net_quantity_qtl IS 'Net quantity in QUINTALS (1 quintal = 100 kg)';


--
-- Name: COLUMN paddy_batches.remaining_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.paddy_batches.remaining_qtl IS 'Remaining in QUINTALS (1 quintal = 100 kg)';


--
-- Name: procurements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.procurements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid NOT NULL,
    supplier_id uuid NOT NULL,
    purchase_rate numeric(12,2) NOT NULL,
    total_amount numeric(14,2) NOT NULL,
    payment_mode public.payment_mode NOT NULL,
    due_date date,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: supplier_payments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.supplier_payments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    supplier_id uuid NOT NULL,
    payment_date date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric(14,2) NOT NULL,
    payment_mode public.payment_mode NOT NULL,
    reference text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    batch_id uuid
);


--
-- Name: suppliers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.suppliers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    phone text,
    address text,
    gstin text,
    outstanding numeric(14,2) DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: batch_payables; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.batch_payables WITH (security_invoker='on') AS
 SELECT b.id AS batch_id,
    b.batch_number,
    b.owner_name,
    b.owner_type,
    b.variety,
    b.net_quantity_qtl,
    b.created_at AS batch_date,
    pr.supplier_id,
    s.name AS supplier_name,
    pr.purchase_rate,
    pr.total_amount,
    pr.payment_mode,
    pr.due_date,
    pr.created_at AS procurement_date,
    COALESCE(p.paid, (0)::numeric) AS paid_amount,
        CASE
            WHEN (pr.id IS NULL) THEN NULL::numeric
            ELSE (pr.total_amount - COALESCE(p.paid, (0)::numeric))
        END AS outstanding,
    (pr.id IS NULL) AS procurement_pending
   FROM (((public.paddy_batches b
     LEFT JOIN public.procurements pr ON ((pr.batch_id = b.id)))
     LEFT JOIN public.suppliers s ON ((s.id = pr.supplier_id)))
     LEFT JOIN ( SELECT supplier_payments.batch_id,
            sum(supplier_payments.amount) AS paid
           FROM public.supplier_payments
          WHERE (supplier_payments.batch_id IS NOT NULL)
          GROUP BY supplier_payments.batch_id) p ON ((p.batch_id = b.id)))
  WHERE (b.owner_type = 'private'::public.owner_type);


--
-- Name: collections; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.collections (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    customer_id uuid NOT NULL,
    receipt_date date DEFAULT CURRENT_DATE NOT NULL,
    amount numeric(14,2) NOT NULL,
    payment_mode public.payment_mode NOT NULL,
    reference text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    batch_id uuid,
    collection_category public.collection_category DEFAULT 'rice_sale'::public.collection_category NOT NULL,
    party_id uuid,
    updated_at timestamp with time zone DEFAULT now(),
    notes text
);


--
-- Name: customers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.customers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    phone text,
    address text,
    gstin text,
    outstanding numeric(14,2) DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    party_category public.party_category DEFAULT 'customer'::public.party_category
);


--
-- Name: sales; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.sales (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    sale_date date DEFAULT CURRENT_DATE NOT NULL,
    dispatch_type public.dispatch_type NOT NULL,
    customer_id uuid,
    agency_id uuid,
    product public.product_type NOT NULL,
    quantity_qtl numeric(12,3) NOT NULL,
    rate numeric(12,2) DEFAULT 0 NOT NULL,
    total_amount numeric(14,2) DEFAULT 0 NOT NULL,
    truck_number text,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    batch_id uuid,
    party_id uuid,
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: batch_receivables; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.batch_receivables WITH (security_invoker='on') AS
 SELECT b.id AS batch_id,
    b.batch_number,
    b.owner_name,
    b.variety,
    sl.customer_id,
    c.name AS customer_name,
    COALESCE(sum(sl.total_amount), (0)::numeric) AS sold_amount,
    COALESCE(max(col.collected), (0)::numeric) AS collected_amount,
        CASE
            WHEN (count(sl.id) = 0) THEN NULL::numeric
            ELSE (COALESCE(sum(sl.total_amount), (0)::numeric) - COALESCE(max(col.collected), (0)::numeric))
        END AS outstanding,
    max(sl.sale_date) AS last_sale_date,
    (count(sl.id) = 0) AS sale_pending
   FROM (((public.paddy_batches b
     LEFT JOIN public.sales sl ON (((sl.batch_id = b.id) AND (sl.dispatch_type = 'sale'::public.dispatch_type) AND (sl.customer_id IS NOT NULL))))
     LEFT JOIN public.customers c ON ((c.id = sl.customer_id)))
     LEFT JOIN ( SELECT collections.batch_id,
            collections.customer_id,
            sum(collections.amount) AS collected
           FROM public.collections
          WHERE (collections.batch_id IS NOT NULL)
          GROUP BY collections.batch_id, collections.customer_id) col ON (((col.batch_id = b.id) AND (col.customer_id = sl.customer_id))))
  GROUP BY b.id, b.batch_number, b.owner_name, b.variety, sl.customer_id, c.name;


--
-- Name: batch_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.batch_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: expenses; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.expenses (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    expense_date date DEFAULT CURRENT_DATE NOT NULL,
    category public.expense_category DEFAULT 'labour'::public.expense_category NOT NULL,
    amount numeric(14,2) NOT NULL,
    payment_mode public.payment_mode NOT NULL,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    party_id uuid,
    updated_at timestamp with time zone DEFAULT now(),
    batch_id uuid
);


--
-- Name: loans; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.loans (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    loan_date date DEFAULT CURRENT_DATE NOT NULL,
    party_type public.loan_party_type NOT NULL,
    party_id uuid,
    party_name text NOT NULL,
    amount numeric(14,2) NOT NULL,
    interest_rate numeric(6,2) DEFAULT 0 NOT NULL,
    payment_mode public.payment_mode NOT NULL,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now()
);


--
-- Name: mill_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.mill_settings (
    id integer DEFAULT 1 NOT NULL,
    opening_balances_set boolean DEFAULT false NOT NULL,
    opening_cash numeric(14,2) DEFAULT 0 NOT NULL,
    opening_bank numeric(14,2) DEFAULT 0 NOT NULL,
    set_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT mill_settings_singleton CHECK ((id = 1))
);


--
-- Name: cash_movements; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.cash_movements AS
 SELECT collections.receipt_date AS dt,
    'in'::text AS direction,
    collections.amount,
    collections.payment_mode,
    'Collection'::text AS source
   FROM public.collections
UNION ALL
 SELECT supplier_payments.payment_date AS dt,
    'out'::text AS direction,
    supplier_payments.amount,
    supplier_payments.payment_mode,
    'Supplier Payment'::text AS source
   FROM public.supplier_payments
UNION ALL
 SELECT expenses.expense_date AS dt,
    'out'::text AS direction,
    expenses.amount,
    expenses.payment_mode,
    'Expense'::text AS source
   FROM public.expenses
UNION ALL
 SELECT (procurements.created_at)::date AS dt,
    'out'::text AS direction,
    procurements.total_amount AS amount,
    procurements.payment_mode,
    'Procurement'::text AS source
   FROM public.procurements
  WHERE (procurements.payment_mode <> 'credit'::public.payment_mode)
UNION ALL
 SELECT loans.loan_date AS dt,
        CASE
            WHEN (loans.party_type = 'borrower'::public.loan_party_type) THEN 'in'::text
            ELSE 'out'::text
        END AS direction,
    loans.amount,
    loans.payment_mode,
        CASE
            WHEN (loans.party_type = 'borrower'::public.loan_party_type) THEN 'Loan Borrowed'::text
            ELSE 'Loan Lent'::text
        END AS source
   FROM public.loans
UNION ALL
 SELECT COALESCE((ms.set_at)::date, CURRENT_DATE) AS dt,
    'in'::text AS direction,
    ms.opening_cash AS amount,
    'cash'::public.payment_mode AS payment_mode,
    'Opening Balance'::text AS source
   FROM public.mill_settings ms
  WHERE (ms.opening_cash > (0)::numeric)
UNION ALL
 SELECT COALESCE((ms.set_at)::date, CURRENT_DATE) AS dt,
    'in'::text AS direction,
    ms.opening_bank AS amount,
    'bank'::public.payment_mode AS payment_mode,
    'Opening Balance'::text AS source
   FROM public.mill_settings ms
  WHERE (ms.opening_bank > (0)::numeric);


--
-- Name: cooked_plant_batch_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.cooked_plant_batch_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: cooked_plant_batch_sources; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooked_plant_batch_sources (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooked_plant_batch_id uuid NOT NULL,
    source_paddy_silo_id uuid NOT NULL,
    paddy_batch_id uuid,
    plant_batch_id uuid,
    dried_plant_batch_id uuid,
    quantity numeric(12,3) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT cooked_plant_batch_sources_one_batch_check CHECK ((((
CASE
    WHEN (paddy_batch_id IS NULL) THEN 0
    ELSE 1
END +
CASE
    WHEN (plant_batch_id IS NULL) THEN 0
    ELSE 1
END) +
CASE
    WHEN (dried_plant_batch_id IS NULL) THEN 0
    ELSE 1
END) = 1)),
    CONSTRAINT cooked_plant_batch_sources_quantity_check CHECK ((quantity > (0)::numeric))
);


--
-- Name: cooked_plant_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooked_plant_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_operation_id uuid NOT NULL,
    paddy_batch_id uuid,
    batch_number integer NOT NULL,
    total_quantity numeric(12,3) NOT NULL,
    unloaded_quantity numeric(12,3) DEFAULT 0 NOT NULL,
    remaining_quantity numeric(12,3) NOT NULL,
    process text NOT NULL,
    variety text NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    process_done text,
    dried_plant_batch_id uuid,
    cooker_plant_batch_id uuid,
    source_load_id uuid,
    lifecycle_version text DEFAULT 'clean_v1'::text,
    CONSTRAINT cooked_plant_batches_remaining_quantity_check CHECK ((remaining_quantity >= (0)::numeric)),
    CONSTRAINT cooked_plant_batches_status_check CHECK ((status = ANY (ARRAY['active'::text, 'unloaded'::text]))),
    CONSTRAINT cooked_plant_batches_total_quantity_check CHECK ((total_quantity > (0)::numeric)),
    CONSTRAINT cooked_plant_batches_unloaded_quantity_check CHECK ((unloaded_quantity >= (0)::numeric))
);


--
-- Name: cooker_analysis_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_analysis_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooked_plant_batch_id uuid,
    stage text NOT NULL,
    broken numeric,
    rice numeric,
    remaining numeric,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    discolour_grain numeric,
    moisture numeric,
    cooker_plant_batch_id uuid,
    analysis_scope text DEFAULT 'individual'::text NOT NULL,
    pending_load_key text,
    processing_load_id uuid,
    output_batch_id uuid,
    cooker_operation_id uuid,
    CONSTRAINT cooker_analysis_records_analysis_scope_check CHECK ((analysis_scope = ANY (ARRAY['individual'::text, 'combined'::text]))),
    CONSTRAINT cooker_analysis_records_broken_check CHECK (((broken IS NULL) OR ((broken >= (0)::numeric) AND (broken <= (100)::numeric)))),
    CONSTRAINT cooker_analysis_records_remaining_check CHECK (((remaining IS NULL) OR ((remaining >= (0)::numeric) AND (remaining <= (100)::numeric)))),
    CONSTRAINT cooker_analysis_records_rice_check CHECK (((rice IS NULL) OR ((rice >= (0)::numeric) AND (rice <= (100)::numeric)))),
    CONSTRAINT cooker_analysis_records_stage_check CHECK ((stage = ANY (ARRAY['before'::text, 'during'::text, 'after'::text])))
);


--
-- Name: cooker_holding_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_holding_entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_id uuid NOT NULL,
    plant_batch_id uuid NOT NULL,
    quantity numeric(12,3) NOT NULL,
    status text DEFAULT 'open'::text NOT NULL,
    entered_at timestamp with time zone DEFAULT now() NOT NULL,
    closed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT cooker_holding_entries_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT cooker_holding_entries_status_check CHECK ((status = ANY (ARRAY['open'::text, 'closed'::text])))
);


--
-- Name: cooker_operation_destinations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_operation_destinations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_operation_id uuid NOT NULL,
    destination_silo_id uuid NOT NULL,
    quantity numeric(12,3) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT cooker_operation_destinations_quantity_check CHECK ((quantity > (0)::numeric))
);


--
-- Name: cooker_operation_sources; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_operation_sources (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_operation_id uuid NOT NULL,
    source_paddy_silo_id uuid NOT NULL,
    paddy_batch_id uuid,
    paddy_issued_for_production_id uuid,
    quantity numeric(12,3) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    dried_plant_batch_id uuid,
    plant_batch_id uuid,
    CONSTRAINT cooker_operation_sources_one_batch_check CHECK ((((
CASE
    WHEN (paddy_batch_id IS NULL) THEN 0
    ELSE 1
END +
CASE
    WHEN (plant_batch_id IS NULL) THEN 0
    ELSE 1
END) +
CASE
    WHEN (dried_plant_batch_id IS NULL) THEN 0
    ELSE 1
END) = 1)),
    CONSTRAINT cooker_operation_sources_quantity_check CHECK ((quantity > (0)::numeric))
);


--
-- Name: cooker_operations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_operations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_id uuid NOT NULL,
    source_paddy_silo_id uuid NOT NULL,
    paddy_batch_id uuid,
    paddy_issued_for_production_id uuid,
    quantity numeric(12,3) NOT NULL,
    process text NOT NULL,
    status text DEFAULT 'issued'::text NOT NULL,
    issued_at timestamp with time zone DEFAULT now() NOT NULL,
    cooking_started_at timestamp with time zone,
    cooking_completed_at timestamp with time zone,
    unload_started_at timestamp with time zone,
    unload_completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    process_done text,
    transfer_completed_at timestamp with time zone,
    dried_plant_batch_id uuid,
    source_variety text,
    source_process text,
    plant_batch_id uuid,
    batch_number integer,
    target_duration_seconds integer,
    actual_duration_seconds integer,
    lifecycle_version text DEFAULT 'clean_v1'::text,
    CONSTRAINT cooker_operations_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT cooker_operations_status_check CHECK ((status = ANY (ARRAY['issued'::text, 'cooking'::text, 'completed'::text, 'unloading'::text, 'unloaded'::text])))
);


--
-- Name: cooker_plant_batch_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.cooker_plant_batch_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: cooker_plant_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_plant_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_operation_id uuid NOT NULL,
    batch_number integer DEFAULT nextval('public.cooker_plant_batch_seq'::regclass) NOT NULL,
    total_quantity numeric(12,3) NOT NULL,
    remaining_quantity numeric(12,3) NOT NULL,
    process text NOT NULL,
    process_done text NOT NULL,
    variety text NOT NULL,
    status text DEFAULT 'issued'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT cooker_plant_batches_process_done_check CHECK ((process_done = ANY (ARRAY['steam'::text, 'boiled'::text]))),
    CONSTRAINT cooker_plant_batches_remaining_quantity_check CHECK ((remaining_quantity >= (0)::numeric)),
    CONSTRAINT cooker_plant_batches_status_check CHECK ((status = ANY (ARRAY['issued'::text, 'cooking'::text, 'completed'::text, 'unloaded'::text]))),
    CONSTRAINT cooker_plant_batches_total_quantity_check CHECK ((total_quantity > (0)::numeric))
);


--
-- Name: cooker_runs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_operation_id uuid NOT NULL,
    run_number integer NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    ended_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    target_duration_seconds integer,
    lineage_key text,
    process_cycle_number integer,
    process_done text,
    CONSTRAINT cooker_runs_target_duration_seconds_check CHECK (((target_duration_seconds IS NULL) OR (target_duration_seconds > 0)))
);


--
-- Name: cooker_unload_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_unload_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooked_plant_batch_id uuid NOT NULL,
    cooker_operation_id uuid NOT NULL,
    cooker_id uuid NOT NULL,
    status text DEFAULT 'transfer_pending'::text NOT NULL,
    unload_quantity numeric(12,3) NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT cooker_unload_batches_status_check CHECK ((status = ANY (ARRAY['transfer_pending'::text, 'completed'::text]))),
    CONSTRAINT cooker_unload_batches_unload_quantity_check CHECK ((unload_quantity > (0)::numeric))
);


--
-- Name: cooker_unload_destinations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cooker_unload_destinations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    cooker_unload_batch_id uuid NOT NULL,
    target_silo_id uuid NOT NULL,
    quantity numeric(12,3) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT cooker_unload_destinations_quantity_check CHECK ((quantity > (0)::numeric))
);


--
-- Name: dried_plant_batch_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.dried_plant_batch_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: dried_plant_batch_sources; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dried_plant_batch_sources (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    dried_plant_batch_id uuid,
    plant_batch_id uuid,
    source_quantity numeric(12,3) DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    dried_source_batch_id uuid,
    cooked_plant_batch_id uuid,
    dryer_run_id uuid,
    CONSTRAINT dried_plant_batch_sources_source_check CHECK ((((
CASE
    WHEN (plant_batch_id IS NULL) THEN 0
    ELSE 1
END +
CASE
    WHEN (dried_source_batch_id IS NULL) THEN 0
    ELSE 1
END) +
CASE
    WHEN (cooked_plant_batch_id IS NULL) THEN 0
    ELSE 1
END) = 1))
);


--
-- Name: dried_plant_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dried_plant_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    dryer_id uuid NOT NULL,
    dryer_run_id uuid,
    batch_number integer NOT NULL,
    total_quantity numeric(12,3) DEFAULT 0 NOT NULL,
    status text DEFAULT 'active'::text NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    unloaded_quantity numeric(12,3) DEFAULT 0,
    remaining_quantity numeric(12,3),
    transfer_pending_at timestamp with time zone,
    transfer_completed_at timestamp with time zone,
    source_load_id uuid,
    lifecycle_version text DEFAULT 'clean_v1'::text
);


--
-- Name: dryer_holding_entries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dryer_holding_entries (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    dryer_id uuid NOT NULL,
    plant_batch_id uuid NOT NULL,
    quantity numeric(12,3) NOT NULL,
    status text DEFAULT 'open'::text NOT NULL,
    entered_at timestamp with time zone DEFAULT now() NOT NULL,
    closed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT dryer_holding_entries_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT dryer_holding_entries_status_check CHECK ((status = ANY (ARRAY['open'::text, 'closed'::text])))
);


--
-- Name: dryer_runs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dryer_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    dryer_id uuid NOT NULL,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    ended_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    plant_batch_id uuid,
    dried_plant_batch_id uuid,
    run_number integer,
    target_duration_seconds integer,
    lineage_key text,
    process_cycle_number integer,
    batch_number integer,
    actual_duration_seconds integer,
    lifecycle_version text DEFAULT 'clean_v1'::text,
    CONSTRAINT dryer_runs_target_duration_seconds_check CHECK (((target_duration_seconds IS NULL) OR (target_duration_seconds > 0)))
);


--
-- Name: dryer_source_allocations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dryer_source_allocations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    drying_session_id text NOT NULL,
    source_silo_id uuid NOT NULL,
    source_type text NOT NULL,
    source_batch_id uuid NOT NULL,
    quantity numeric(12,3) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    plant_batch_id uuid,
    CONSTRAINT dryer_source_allocations_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT dryer_source_allocations_source_type_check CHECK ((source_type = ANY (ARRAY['plant_batch'::text, 'dried_plant_batch'::text, 'cooked_plant_batch'::text, 'paddy_batch'::text])))
);


--
-- Name: drying_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.drying_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    issued_group_key text,
    paddy_issued_for_production_id uuid,
    dryer_id uuid,
    paddy_silo_id uuid,
    qty numeric(12,3) DEFAULT 0 NOT NULL,
    status text DEFAULT 'issued'::text NOT NULL,
    unload_silo_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    unloaded_at timestamp with time zone,
    silo_selection_order integer,
    dryer_selection_order integer,
    drying_session_id text,
    plant_batch_id uuid,
    process text,
    variety text,
    dried_plant_batch_id uuid
);


--
-- Name: COLUMN drying_events.qty; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.drying_events.qty IS 'Quantity in TONS';


--
-- Name: dryer_transfer_events; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.dryer_transfer_events AS
 SELECT id,
    issued_group_key,
    paddy_issued_for_production_id,
    dryer_id,
    paddy_silo_id,
    qty,
    status,
    unload_silo_id,
    created_at,
    unloaded_at,
    silo_selection_order,
    dryer_selection_order,
    drying_session_id
   FROM public.drying_events e
  WHERE ((paddy_silo_id IS NOT NULL) AND (dryer_id IS NOT NULL) AND ((status = 'issued'::text) OR (status = 'unloaded'::text)));


--
-- Name: VIEW dryer_transfer_events; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON VIEW public.dryer_transfer_events IS 'Transfer records for the physical Paddy Silo -> Dryer movement. The actual table remains drying_events because the later drying lifecycle also uses it.';


--
-- Name: godown_lot_inventory; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.godown_lot_inventory (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    godown_id uuid NOT NULL,
    lot_number text NOT NULL,
    quantity_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: godown_lots; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.godown_lots (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    lot_number text NOT NULL,
    storage_place_id uuid NOT NULL,
    batch_id uuid,
    quantity numeric DEFAULT 0 NOT NULL,
    source_event_id uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: govt_agencies; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.govt_agencies (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    contact text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: govt_obligations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.govt_obligations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    agency_id uuid,
    batch_id uuid,
    paddy_received_qtl numeric(12,3) NOT NULL,
    rice_due_qtl numeric(12,3) NOT NULL,
    rice_returned_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: holding_movements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holding_movements (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    holding_id uuid NOT NULL,
    movement_type text NOT NULL,
    qty numeric DEFAULT 0 NOT NULL,
    movement_time timestamp with time zone DEFAULT now() NOT NULL,
    source_location_id uuid,
    destination_location_id uuid,
    operator_id uuid,
    operator_name text,
    note text,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: holdings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.holdings (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_number text,
    parent_batch_id uuid,
    variety text,
    quantity_loaded numeric DEFAULT 0 NOT NULL,
    load_time timestamp with time zone DEFAULT now() NOT NULL,
    quantity_unloaded_total numeric DEFAULT 0 NOT NULL,
    remaining_quantity numeric DEFAULT 0 NOT NULL,
    source_location_id uuid,
    current_location_id uuid,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: input_batch_timeline; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.input_batch_timeline (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    paddy_issued_id uuid NOT NULL,
    action text NOT NULL,
    actor_id uuid,
    actor_email text,
    summary text,
    details jsonb,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: interest_calculations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.interest_calculations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    loan_id uuid NOT NULL,
    due_date date NOT NULL,
    principal_amount numeric(14,2) NOT NULL,
    interest_rate numeric(6,2) NOT NULL,
    interest_amount numeric(14,2) NOT NULL,
    status text DEFAULT 'pending'::text NOT NULL,
    paid_at timestamp with time zone,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: inventory; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.inventory (
    product public.product_type NOT NULL,
    quantity_qtl numeric(14,3) DEFAULT 0 NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: mill_analysis_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.mill_analysis_records (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    mill_transfer_id uuid NOT NULL,
    stage text NOT NULL,
    broken numeric,
    rice numeric,
    discolour_grain numeric,
    moisture numeric,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    CONSTRAINT mill_analysis_records_broken_check CHECK (((broken IS NULL) OR ((broken >= (0)::numeric) AND (broken <= (100)::numeric)))),
    CONSTRAINT mill_analysis_records_discolour_grain_check CHECK (((discolour_grain IS NULL) OR ((discolour_grain >= (0)::numeric) AND (discolour_grain <= (100)::numeric)))),
    CONSTRAINT mill_analysis_records_moisture_check CHECK (((moisture IS NULL) OR ((moisture >= (0)::numeric) AND (moisture <= (100)::numeric)))),
    CONSTRAINT mill_analysis_records_rice_check CHECK (((rice IS NULL) OR ((rice >= (0)::numeric) AND (rice <= (100)::numeric)))),
    CONSTRAINT mill_analysis_records_stage_check CHECK ((stage = ANY (ARRAY['before'::text, 'during'::text, 'after'::text])))
);


--
-- Name: mill_transfers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.mill_transfers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    source_silo_id uuid NOT NULL,
    source_event_id uuid NOT NULL,
    paddy_batch_id uuid NOT NULL,
    paddy_issued_for_production_id uuid NOT NULL,
    batch_number text NOT NULL,
    quantity numeric(12,3) NOT NULL,
    variety text NOT NULL,
    process text NOT NULL,
    status text DEFAULT 'issued'::text NOT NULL,
    issued_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT mill_transfers_quantity_check CHECK ((quantity > (0)::numeric)),
    CONSTRAINT mill_transfers_status_check CHECK ((status = ANY (ARRAY['issued'::text, 'completed'::text])))
);


--
-- Name: paddy_intakes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.paddy_intakes (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid NOT NULL,
    intake_date date DEFAULT CURRENT_DATE NOT NULL,
    truck_number text,
    gross_weight_qtl numeric(12,3) NOT NULL,
    tare_weight_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    deduction_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    net_quantity_qtl numeric(12,3) NOT NULL,
    moisture_pct numeric(5,2),
    remarks text,
    photo_urls text[] DEFAULT '{}'::text[],
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    number_of_bags integer,
    bag_size text,
    lot_number text,
    truck_owner_name text,
    truck_owner_number text,
    truck_owner_party_id uuid,
    unload_started_at timestamp with time zone,
    unload_completed_at timestamp with time zone,
    purchase_rate_qtl numeric(12,2),
    truck_sheet_number text,
    paddy_silo_id uuid,
    batti_id uuid
);


--
-- Name: COLUMN paddy_intakes.gross_weight_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.paddy_intakes.gross_weight_qtl IS 'Gross weight in QUINTALS (1 quintal = 100 kg)';


--
-- Name: COLUMN paddy_intakes.tare_weight_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.paddy_intakes.tare_weight_qtl IS 'Tare weight in QUINTALS (1 quintal = 100 kg)';


--
-- Name: COLUMN paddy_intakes.deduction_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.paddy_intakes.deduction_qtl IS 'Deduction in QUINTALS (1 quintal = 100 kg)';


--
-- Name: COLUMN paddy_intakes.net_quantity_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.paddy_intakes.net_quantity_qtl IS 'Net quantity in QUINTALS (1 quintal = 100 kg)';


--
-- Name: COLUMN paddy_intakes.purchase_rate_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.paddy_intakes.purchase_rate_qtl IS 'Optional default purchase rate in INR per quintal for this intake';


--
-- Name: paddy_issue_batch_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.paddy_issue_batch_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: paddy_issued_for_production; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.paddy_issued_for_production (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid NOT NULL,
    issued_qty numeric(12,3) NOT NULL,
    used_qty numeric(12,3) DEFAULT 0 NOT NULL,
    issued_date timestamp with time zone NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    issue_name text,
    issued_by uuid,
    issued_by_email text,
    issued_at timestamp with time zone DEFAULT now(),
    process text,
    is_deleted boolean DEFAULT false NOT NULL,
    deleted_at timestamp with time zone,
    deleted_by uuid,
    deleted_by_email text,
    deleted_action text,
    auto_issued boolean DEFAULT false,
    is_reversed boolean DEFAULT false,
    drying_event_id uuid,
    status text
);


--
-- Name: paddy_issued_for_production_delete_actions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.paddy_issued_for_production_delete_actions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    paddy_issued_for_production_id uuid NOT NULL,
    action text NOT NULL,
    deleted_by uuid,
    deleted_by_email text,
    deleted_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: paddy_production_issues; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.paddy_production_issues (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_id uuid NOT NULL,
    quantity_qtl numeric(12,3) NOT NULL,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: parties; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.parties (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    name text NOT NULL,
    party_category public.party_category DEFAULT 'supplier'::public.party_category NOT NULL,
    phone text,
    truck_number text,
    default_expense_category public.expense_category DEFAULT 'labour'::public.expense_category NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    default_collection_category public.collection_category DEFAULT 'rice_sale'::public.collection_category NOT NULL,
    updated_by uuid
);


--
-- Name: pending_issue_activity_states; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.pending_issue_activity_states (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    drying_session_id text NOT NULL,
    storage_place_id uuid NOT NULL,
    previous_activity_status text,
    previous_drying_status text,
    created_at timestamp with time zone DEFAULT now()
);


--
-- Name: plant_batch_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.plant_batch_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: plant_batch_source_allocations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plant_batch_source_allocations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    plant_batch_id uuid NOT NULL,
    source_silo_id uuid,
    source_batch_type text NOT NULL,
    source_batch_id uuid,
    source_issue_id uuid,
    quantity numeric(12,3) NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT plant_batch_source_allocations_quantity_check CHECK ((quantity > (0)::numeric))
);


--
-- Name: plant_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.plant_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    drying_session_id text NOT NULL,
    plant_batch_number integer NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    paddy_batch_id uuid,
    allocation_identity_key text,
    originating_issue_id uuid,
    source_batch_type text,
    source_batch_id uuid,
    issued_quantity numeric(12,3),
    lifecycle_version text DEFAULT 'clean_v1'::text
);


--
-- Name: TABLE plant_batches; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON TABLE public.plant_batches IS 'Parent entity for the overall operational Plant Batch; technical drying_session_id remains as the existing compatibility key.';


--
-- Name: COLUMN plant_batches.drying_session_id; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.plant_batches.drying_session_id IS 'Existing technical session identifier kept for compatibility with current drying workflow and relationships.';


--
-- Name: COLUMN plant_batches.plant_batch_number; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.plant_batches.plant_batch_number IS 'Human-readable sequential Plant Batch number shown in the UI, resets with master reset only.';


--
-- Name: polish_batch_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.polish_batch_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: polishing_batch_destinations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.polishing_batch_destinations (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    polishing_batch_id uuid NOT NULL,
    final_rice_silo_id uuid NOT NULL,
    quantity_qtl numeric(12,3),
    remaining_qty_qtl numeric(12,3),
    sequence_no integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: polishing_batch_polishers; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.polishing_batch_polishers (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    polishing_batch_id uuid NOT NULL,
    polisher_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: polishing_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.polishing_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_number text NOT NULL,
    rice_batch_id uuid NOT NULL,
    input_qty_qtl numeric(12,3) NOT NULL,
    output_qty_qtl numeric(12,3),
    status text DEFAULT 'in_progress'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    completed_at timestamp with time zone,
    completed_by uuid
);


--
-- Name: polishing_runs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.polishing_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    production_run_id uuid,
    process_date date NOT NULL,
    input_rice_qty numeric(12,3) NOT NULL,
    output_polished_rice_qty numeric(12,3),
    polishing_recovery_pct numeric(5,2),
    rice_silo_id uuid,
    notes text,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    rice_batch_id uuid,
    polishing_batch_id uuid,
    process text,
    CONSTRAINT polishing_runs_input_rice_qty_check CHECK ((input_rice_qty > (0)::numeric)),
    CONSTRAINT polishing_runs_output_polished_rice_qty_check CHECK (((output_polished_rice_qty IS NULL) OR (output_polished_rice_qty > (0)::numeric)))
);


--
-- Name: process_cycle_history; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.process_cycle_history (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    lineage_key text NOT NULL,
    cycle_number integer NOT NULL,
    process_type text NOT NULL,
    process_name text NOT NULL,
    dryer_run_id uuid,
    cooker_run_id uuid,
    started_at timestamp with time zone NOT NULL,
    ended_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    physical_place_id uuid,
    CONSTRAINT process_cycle_history_check CHECK (((dryer_run_id IS NOT NULL) <> (cooker_run_id IS NOT NULL))),
    CONSTRAINT process_cycle_history_process_type_check CHECK ((process_type = ANY (ARRAY['dryer'::text, 'cooker'::text])))
);


--
-- Name: production_runs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.production_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    run_date date DEFAULT CURRENT_DATE NOT NULL,
    batch_id uuid NOT NULL,
    paddy_used_qtl numeric(12,3) NOT NULL,
    rice_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    bran_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    broken_rice_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    husk_qtl numeric(12,3) DEFAULT 0 NOT NULL,
    recovery_pct numeric(6,2) GENERATED ALWAYS AS (
CASE
    WHEN (paddy_used_qtl > (0)::numeric) THEN round(((rice_qtl / paddy_used_qtl) * (100)::numeric), 2)
    ELSE (0)::numeric
END) STORED,
    notes text,
    created_by uuid,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    paddy_issued_for_production_id uuid,
    batti_id uuid,
    rice_silo_id uuid,
    paddy_silo_id uuid,
    process text
);


--
-- Name: COLUMN production_runs.paddy_used_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.production_runs.paddy_used_qtl IS 'Paddy used in TONS';


--
-- Name: COLUMN production_runs.rice_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.production_runs.rice_qtl IS 'Output rice in TONS';


--
-- Name: COLUMN production_runs.bran_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.production_runs.bran_qtl IS 'Output bran in TONS';


--
-- Name: COLUMN production_runs.broken_rice_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.production_runs.broken_rice_qtl IS 'Output broken rice in TONS';


--
-- Name: COLUMN production_runs.husk_qtl; Type: COMMENT; Schema: public; Owner: -
--

COMMENT ON COLUMN public.production_runs.husk_qtl IS 'Output husk in TONS';


--
-- Name: profiles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.profiles (
    id uuid NOT NULL,
    username text,
    full_name text,
    email text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    role_name text,
    CONSTRAINT profiles_role_name_length_check CHECK (((role_name IS NULL) OR ((char_length(btrim(role_name)) >= 1) AND (char_length(btrim(role_name)) <= 80))))
);


--
-- Name: push_alarm_deliveries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.push_alarm_deliveries (
    run_key text NOT NULL,
    delivered_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: push_subscriptions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.push_subscriptions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    endpoint text NOT NULL,
    p256dh text NOT NULL,
    auth text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: rice_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rice_batches (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    batch_number text NOT NULL,
    quantity_qtl numeric(12,3) NOT NULL,
    remaining_qtl numeric(12,3) NOT NULL,
    grade text,
    variety text,
    status public.batch_status DEFAULT 'available'::public.batch_status NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    source_production_run_id uuid,
    source_mill_batch_id uuid,
    source_rice_batch_id uuid,
    current_silo_id uuid,
    polish_count integer DEFAULT 0 NOT NULL,
    polish_status text DEFAULT 'Unpolished'::text NOT NULL,
    polish_history jsonb DEFAULT '[]'::jsonb NOT NULL,
    movement_history jsonb DEFAULT '[]'::jsonb NOT NULL,
    mill_issued_id uuid,
    rice_silo_id uuid,
    lot_number text,
    process text
);


--
-- Name: rice_sales; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rice_sales (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    production_run_id uuid NOT NULL,
    party_id uuid,
    quantity numeric(12,3) NOT NULL,
    sale_date date NOT NULL,
    notes text,
    user_id uuid DEFAULT auth.uid() NOT NULL,
    CONSTRAINT rice_sales_quantity_check CHECK ((quantity > (0)::numeric))
);


--
-- Name: storage_activity_events; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.storage_activity_events (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    physical_place_id uuid NOT NULL,
    event_type text NOT NULL,
    workflow_type text NOT NULL,
    workflow_id uuid,
    quantity numeric(12,3),
    unit text,
    source_place_id uuid,
    destination_place_id uuid,
    event_at timestamp with time zone NOT NULL,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    created_by uuid,
    plant_batch_id uuid,
    processing_load_id uuid,
    output_batch_id uuid,
    CONSTRAINT storage_activity_events_event_type_check CHECK ((event_type = ANY (ARRAY['loading_started'::text, 'loaded'::text, 'unloading_started'::text, 'unloaded'::text, 'issued_to_production'::text, 'drying_started'::text, 'drying_completed'::text, 'cooking_started'::text, 'cooking_completed'::text, 'operation_cancelled'::text]))),
    CONSTRAINT storage_activity_events_metadata_object_check CHECK ((jsonb_typeof(metadata) = 'object'::text)),
    CONSTRAINT storage_activity_events_quantity_check CHECK (((quantity IS NULL) OR (quantity >= (0)::numeric))),
    CONSTRAINT storage_activity_events_quantity_unit_check CHECK (((quantity IS NULL) OR (unit IS NOT NULL))),
    CONSTRAINT storage_activity_events_unit_check CHECK (((unit IS NULL) OR (unit = ANY (ARRAY['qtl'::text, 'ton'::text])))),
    CONSTRAINT storage_activity_events_workflow_type_check CHECK ((workflow_type = ANY (ARRAY['paddy_intake'::text, 'issue_to_production'::text, 'issue_to_dryer'::text, 'drying'::text, 'dryer_unload'::text, 'cooker_load'::text, 'cooking'::text, 'cooker_unload'::text, 'issue_to_mill'::text, 'rice_silo_transfer'::text, 'final_rice_transfer'::text])))
);


--
-- Name: storage_location_locks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.storage_location_locks (
    storage_place_id uuid NOT NULL,
    workflow_type text NOT NULL,
    workflow_id text NOT NULL,
    state text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: storage_places; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.storage_places (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    type text NOT NULL,
    name text NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    quantity numeric(12,3),
    capacity numeric(12,3),
    activity_status text,
    loading_started_at timestamp with time zone,
    loaded_at timestamp with time zone,
    loading_issue_id uuid,
    loading_qty_qtl numeric,
    loading_batti_id uuid,
    loading_process text,
    loading_variety text,
    loading_started_by uuid,
    loading_completed_by uuid,
    drying_completed_at timestamp with time zone,
    drying_status text,
    drying_started_at timestamp with time zone,
    drying_qty numeric,
    drying_session_id text,
    drying_started_by uuid,
    drying_completed_by uuid,
    dryer_operating_status text DEFAULT 'off'::text,
    unloading_qty numeric,
    remarks text,
    loading_ended_at timestamp with time zone,
    unloading_started_at timestamp with time zone,
    unloading_ended_at timestamp with time zone,
    CONSTRAINT storage_places_dryer_operating_status_check CHECK ((dryer_operating_status = ANY (ARRAY['off'::text, 'running'::text, NULL::text]))),
    CONSTRAINT storage_places_drying_status_check CHECK ((drying_status = ANY (ARRAY['unloading'::text, 'loading'::text, 'holding'::text, NULL::text])))
);


--
-- Name: transaction_audit_log; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.transaction_audit_log (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    record_type text NOT NULL,
    record_id uuid NOT NULL,
    action text NOT NULL,
    entity text NOT NULL,
    summary text NOT NULL,
    old_values jsonb,
    new_values jsonb,
    actor_id uuid,
    actor_email text,
    actor_roles text[],
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


--
-- Name: user_roles; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_roles (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    user_id uuid NOT NULL,
    role public.app_role NOT NULL
);


--
-- Name: user_tab_permissions; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.user_tab_permissions (
    user_id uuid NOT NULL,
    tab_path text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT user_tab_permissions_tab_path_check CHECK ((tab_path = ANY (ARRAY['/dashboard'::text, '/transactions'::text, '/inventory'::text, '/intake'::text, '/batches'::text, '/production'::text, '/plant'::text, '/mill'::text, '/production-output'::text, '/sales'::text, '/input-batches'::text, '/silos'::text, '/pending-amounts'::text, '/accountant-batches'::text, '/expenses'::text, '/collections'::text, '/cashbook'::text, '/bankbook'::text, '/loans'::text, '/suppliers'::text, '/customers'::text, '/parties'::text, '/govt-obligations'::text, '/reports'::text, '/users'::text, '/attendance'::text, '/storage'::text, '@action:issue_to_production_manager'::text])))
);


--
-- Name: active_unload_batches active_unload_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_unload_batches
    ADD CONSTRAINT active_unload_batches_pkey PRIMARY KEY (id);


--
-- Name: active_unload_destinations active_unload_destinations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_unload_destinations
    ADD CONSTRAINT active_unload_destinations_pkey PRIMARY KEY (id);


--
-- Name: analysis_records analysis_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_records
    ADD CONSTRAINT analysis_records_pkey PRIMARY KEY (id);


--
-- Name: batch_audit_log batch_audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.batch_audit_log
    ADD CONSTRAINT batch_audit_log_pkey PRIMARY KEY (id);


--
-- Name: collections collections_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_pkey PRIMARY KEY (id);


--
-- Name: cooked_plant_batch_sources cooked_plant_batch_sources_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batch_sources
    ADD CONSTRAINT cooked_plant_batch_sources_pkey PRIMARY KEY (id);


--
-- Name: cooked_plant_batches cooked_plant_batches_batch_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batches
    ADD CONSTRAINT cooked_plant_batches_batch_number_key UNIQUE (batch_number);


--
-- Name: cooked_plant_batches cooked_plant_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batches
    ADD CONSTRAINT cooked_plant_batches_pkey PRIMARY KEY (id);


--
-- Name: cooker_analysis_records cooker_analysis_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_analysis_records
    ADD CONSTRAINT cooker_analysis_records_pkey PRIMARY KEY (id);


--
-- Name: cooker_holding_entries cooker_holding_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_holding_entries
    ADD CONSTRAINT cooker_holding_entries_pkey PRIMARY KEY (id);


--
-- Name: cooker_operation_destinations cooker_operation_destinations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_destinations
    ADD CONSTRAINT cooker_operation_destinations_pkey PRIMARY KEY (id);


--
-- Name: cooker_operation_sources cooker_operation_sources_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_sources
    ADD CONSTRAINT cooker_operation_sources_pkey PRIMARY KEY (id);


--
-- Name: cooker_operations cooker_operations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operations
    ADD CONSTRAINT cooker_operations_pkey PRIMARY KEY (id);


--
-- Name: cooker_plant_batches cooker_plant_batches_cooker_operation_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_plant_batches
    ADD CONSTRAINT cooker_plant_batches_cooker_operation_id_key UNIQUE (cooker_operation_id);


--
-- Name: cooker_plant_batches cooker_plant_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_plant_batches
    ADD CONSTRAINT cooker_plant_batches_pkey PRIMARY KEY (id);


--
-- Name: cooker_runs cooker_runs_cooker_operation_id_run_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_runs
    ADD CONSTRAINT cooker_runs_cooker_operation_id_run_number_key UNIQUE (cooker_operation_id, run_number);


--
-- Name: cooker_runs cooker_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_runs
    ADD CONSTRAINT cooker_runs_pkey PRIMARY KEY (id);


--
-- Name: cooker_unload_batches cooker_unload_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_unload_batches
    ADD CONSTRAINT cooker_unload_batches_pkey PRIMARY KEY (id);


--
-- Name: cooker_unload_destinations cooker_unload_destinations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_unload_destinations
    ADD CONSTRAINT cooker_unload_destinations_pkey PRIMARY KEY (id);


--
-- Name: customers customers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.customers
    ADD CONSTRAINT customers_pkey PRIMARY KEY (id);


--
-- Name: dried_plant_batch_sources dried_plant_batch_sources_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batch_sources
    ADD CONSTRAINT dried_plant_batch_sources_pkey PRIMARY KEY (id);


--
-- Name: dried_plant_batches dried_plant_batches_batch_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batches
    ADD CONSTRAINT dried_plant_batches_batch_number_key UNIQUE (batch_number);


--
-- Name: dried_plant_batches dried_plant_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batches
    ADD CONSTRAINT dried_plant_batches_pkey PRIMARY KEY (id);


--
-- Name: dryer_holding_entries dryer_holding_entries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_holding_entries
    ADD CONSTRAINT dryer_holding_entries_pkey PRIMARY KEY (id);


--
-- Name: dryer_runs dryer_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_runs
    ADD CONSTRAINT dryer_runs_pkey PRIMARY KEY (id);


--
-- Name: dryer_source_allocations dryer_source_allocations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_source_allocations
    ADD CONSTRAINT dryer_source_allocations_pkey PRIMARY KEY (id);


--
-- Name: drying_events drying_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drying_events
    ADD CONSTRAINT drying_events_pkey PRIMARY KEY (id);


--
-- Name: expenses expenses_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT expenses_pkey PRIMARY KEY (id);


--
-- Name: godown_lot_inventory godown_lot_inventory_godown_id_lot_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.godown_lot_inventory
    ADD CONSTRAINT godown_lot_inventory_godown_id_lot_number_key UNIQUE (godown_id, lot_number);


--
-- Name: godown_lot_inventory godown_lot_inventory_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.godown_lot_inventory
    ADD CONSTRAINT godown_lot_inventory_pkey PRIMARY KEY (id);


--
-- Name: godown_lots godown_lots_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.godown_lots
    ADD CONSTRAINT godown_lots_pkey PRIMARY KEY (id);


--
-- Name: govt_agencies govt_agencies_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.govt_agencies
    ADD CONSTRAINT govt_agencies_pkey PRIMARY KEY (id);


--
-- Name: govt_obligations govt_obligations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.govt_obligations
    ADD CONSTRAINT govt_obligations_pkey PRIMARY KEY (id);


--
-- Name: holding_movements holding_movements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_movements
    ADD CONSTRAINT holding_movements_pkey PRIMARY KEY (id);


--
-- Name: holdings holdings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holdings
    ADD CONSTRAINT holdings_pkey PRIMARY KEY (id);


--
-- Name: input_batch_timeline input_batch_timeline_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.input_batch_timeline
    ADD CONSTRAINT input_batch_timeline_pkey PRIMARY KEY (id);


--
-- Name: interest_calculations interest_calculations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.interest_calculations
    ADD CONSTRAINT interest_calculations_pkey PRIMARY KEY (id);


--
-- Name: inventory inventory_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.inventory
    ADD CONSTRAINT inventory_pkey PRIMARY KEY (product);


--
-- Name: loans loans_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loans
    ADD CONSTRAINT loans_pkey PRIMARY KEY (id);


--
-- Name: mill_analysis_records mill_analysis_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_analysis_records
    ADD CONSTRAINT mill_analysis_records_pkey PRIMARY KEY (id);


--
-- Name: mill_settings mill_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_settings
    ADD CONSTRAINT mill_settings_pkey PRIMARY KEY (id);


--
-- Name: mill_transfers mill_transfers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_transfers
    ADD CONSTRAINT mill_transfers_pkey PRIMARY KEY (id);


--
-- Name: paddy_batches paddy_batches_batch_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_batches
    ADD CONSTRAINT paddy_batches_batch_number_key UNIQUE (batch_number);


--
-- Name: paddy_batches paddy_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_batches
    ADD CONSTRAINT paddy_batches_pkey PRIMARY KEY (id);


--
-- Name: paddy_intakes paddy_intakes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_intakes
    ADD CONSTRAINT paddy_intakes_pkey PRIMARY KEY (id);


--
-- Name: paddy_issued_for_production_delete_actions paddy_issued_for_production_delete_actions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production_delete_actions
    ADD CONSTRAINT paddy_issued_for_production_delete_actions_pkey PRIMARY KEY (id);


--
-- Name: paddy_issued_for_production paddy_issued_for_production_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production
    ADD CONSTRAINT paddy_issued_for_production_pkey PRIMARY KEY (id);


--
-- Name: paddy_production_issues paddy_production_issues_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_production_issues
    ADD CONSTRAINT paddy_production_issues_pkey PRIMARY KEY (id);


--
-- Name: parties parties_name_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties
    ADD CONSTRAINT parties_name_key UNIQUE (name);


--
-- Name: parties parties_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties
    ADD CONSTRAINT parties_pkey PRIMARY KEY (id);


--
-- Name: pending_issue_activity_states pending_issue_activity_states_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_issue_activity_states
    ADD CONSTRAINT pending_issue_activity_states_pkey PRIMARY KEY (id);


--
-- Name: plant_batch_source_allocations plant_batch_source_allocations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batch_source_allocations
    ADD CONSTRAINT plant_batch_source_allocations_pkey PRIMARY KEY (id);


--
-- Name: plant_batches plant_batches_drying_session_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batches
    ADD CONSTRAINT plant_batches_drying_session_id_key UNIQUE (drying_session_id);


--
-- Name: plant_batches plant_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batches
    ADD CONSTRAINT plant_batches_pkey PRIMARY KEY (id);


--
-- Name: plant_batches plant_batches_plant_batch_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batches
    ADD CONSTRAINT plant_batches_plant_batch_number_key UNIQUE (plant_batch_number);


--
-- Name: polishing_batch_destinations polishing_batch_destinations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batch_destinations
    ADD CONSTRAINT polishing_batch_destinations_pkey PRIMARY KEY (id);


--
-- Name: polishing_batch_polishers polishing_batch_polishers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batch_polishers
    ADD CONSTRAINT polishing_batch_polishers_pkey PRIMARY KEY (id);


--
-- Name: polishing_batch_polishers polishing_batch_polishers_polishing_batch_id_polisher_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batch_polishers
    ADD CONSTRAINT polishing_batch_polishers_polishing_batch_id_polisher_id_key UNIQUE (polishing_batch_id, polisher_id);


--
-- Name: polishing_batches polishing_batches_batch_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batches
    ADD CONSTRAINT polishing_batches_batch_number_key UNIQUE (batch_number);


--
-- Name: polishing_batches polishing_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batches
    ADD CONSTRAINT polishing_batches_pkey PRIMARY KEY (id);


--
-- Name: polishing_runs polishing_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_runs
    ADD CONSTRAINT polishing_runs_pkey PRIMARY KEY (id);


--
-- Name: process_cycle_history process_cycle_history_cooker_run_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.process_cycle_history
    ADD CONSTRAINT process_cycle_history_cooker_run_id_key UNIQUE (cooker_run_id);


--
-- Name: process_cycle_history process_cycle_history_dryer_run_id_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.process_cycle_history
    ADD CONSTRAINT process_cycle_history_dryer_run_id_key UNIQUE (dryer_run_id);


--
-- Name: process_cycle_history process_cycle_history_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.process_cycle_history
    ADD CONSTRAINT process_cycle_history_pkey PRIMARY KEY (id);


--
-- Name: procurements procurements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.procurements
    ADD CONSTRAINT procurements_pkey PRIMARY KEY (id);


--
-- Name: production_runs production_runs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.production_runs
    ADD CONSTRAINT production_runs_pkey PRIMARY KEY (id);


--
-- Name: profiles profiles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_pkey PRIMARY KEY (id);


--
-- Name: profiles profiles_username_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_username_key UNIQUE (username);


--
-- Name: push_alarm_deliveries push_alarm_deliveries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_alarm_deliveries
    ADD CONSTRAINT push_alarm_deliveries_pkey PRIMARY KEY (run_key);


--
-- Name: push_subscriptions push_subscriptions_endpoint_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT push_subscriptions_endpoint_key UNIQUE (endpoint);


--
-- Name: push_subscriptions push_subscriptions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT push_subscriptions_pkey PRIMARY KEY (id);


--
-- Name: rice_batches rice_batches_batch_number_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_batch_number_key UNIQUE (batch_number);


--
-- Name: rice_batches rice_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_pkey PRIMARY KEY (id);


--
-- Name: rice_sales rice_sales_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_sales
    ADD CONSTRAINT rice_sales_pkey PRIMARY KEY (id);


--
-- Name: sales sales_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_pkey PRIMARY KEY (id);


--
-- Name: storage_activity_events storage_activity_events_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_activity_events
    ADD CONSTRAINT storage_activity_events_pkey PRIMARY KEY (id);


--
-- Name: storage_location_locks storage_location_locks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_location_locks
    ADD CONSTRAINT storage_location_locks_pkey PRIMARY KEY (storage_place_id);


--
-- Name: storage_places storage_places_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_places
    ADD CONSTRAINT storage_places_pkey PRIMARY KEY (id);


--
-- Name: supplier_payments supplier_payments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.supplier_payments
    ADD CONSTRAINT supplier_payments_pkey PRIMARY KEY (id);


--
-- Name: suppliers suppliers_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.suppliers
    ADD CONSTRAINT suppliers_pkey PRIMARY KEY (id);


--
-- Name: transaction_audit_log transaction_audit_log_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transaction_audit_log
    ADD CONSTRAINT transaction_audit_log_pkey PRIMARY KEY (id);


--
-- Name: pending_issue_activity_states uq_pending_issue_per_storage_session; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_issue_activity_states
    ADD CONSTRAINT uq_pending_issue_per_storage_session UNIQUE (drying_session_id, storage_place_id);


--
-- Name: user_roles user_roles_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_pkey PRIMARY KEY (id);


--
-- Name: user_roles user_roles_user_id_role_key; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_user_id_role_key UNIQUE (user_id, role);


--
-- Name: user_tab_permissions user_tab_permissions_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_tab_permissions
    ADD CONSTRAINT user_tab_permissions_pkey PRIMARY KEY (user_id, tab_path);


--
-- Name: batch_audit_log_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX batch_audit_log_batch_idx ON public.batch_audit_log USING btree (batch_id, created_at DESC);


--
-- Name: coll_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX coll_batch_idx ON public.collections USING btree (batch_id);


--
-- Name: godown_lots_unique_lot_per_place; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX godown_lots_unique_lot_per_place ON public.godown_lots USING btree (lot_number, storage_place_id);


--
-- Name: idx_active_unload_batches_dried_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_active_unload_batches_dried_id ON public.active_unload_batches USING btree (dried_plant_batch_id);


--
-- Name: idx_active_unload_batches_dryer_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_active_unload_batches_dryer_id ON public.active_unload_batches USING btree (dryer_id);


--
-- Name: idx_active_unload_batches_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_active_unload_batches_status ON public.active_unload_batches USING btree (status);


--
-- Name: idx_active_unload_destinations_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_active_unload_destinations_batch_id ON public.active_unload_destinations USING btree (active_unload_batch_id);


--
-- Name: idx_active_unload_destinations_silo_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_active_unload_destinations_silo_id ON public.active_unload_destinations USING btree (target_silo_id);


--
-- Name: idx_analysis_records_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_analysis_records_created_at ON public.analysis_records USING btree (created_at DESC);


--
-- Name: idx_analysis_records_dried_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_analysis_records_dried_plant_batch_id ON public.analysis_records USING btree (dried_plant_batch_id);


--
-- Name: idx_analysis_records_group_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_analysis_records_group_key ON public.analysis_records USING btree (analysis_group_key, created_at DESC);


--
-- Name: idx_analysis_records_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_analysis_records_plant_batch_id ON public.analysis_records USING btree (plant_batch_id);


--
-- Name: idx_analysis_records_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_analysis_records_session_id ON public.analysis_records USING btree (drying_session_id);


--
-- Name: idx_analysis_records_stage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_analysis_records_stage ON public.analysis_records USING btree (stage);


--
-- Name: idx_collections_category; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_collections_category ON public.collections USING btree (collection_category);


--
-- Name: idx_collections_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_collections_party_id ON public.collections USING btree (party_id);


--
-- Name: idx_cooked_batches_dried_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooked_batches_dried_batch_id ON public.cooked_plant_batches USING btree (dried_plant_batch_id);


--
-- Name: idx_cooked_batches_operation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooked_batches_operation ON public.cooked_plant_batches USING btree (cooker_operation_id);


--
-- Name: idx_cooked_batches_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooked_batches_status ON public.cooked_plant_batches USING btree (status);


--
-- Name: idx_cooked_plant_batch_sources_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooked_plant_batch_sources_batch ON public.cooked_plant_batch_sources USING btree (cooked_plant_batch_id);


--
-- Name: idx_cooker_analysis_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_analysis_batch ON public.cooker_analysis_records USING btree (cooked_plant_batch_id, created_at DESC);


--
-- Name: idx_cooker_analysis_operation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_analysis_operation ON public.cooker_analysis_records USING btree (cooker_operation_id, created_at DESC);


--
-- Name: idx_cooker_analysis_plant_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_analysis_plant_batch ON public.cooker_analysis_records USING btree (cooker_plant_batch_id, created_at DESC);


--
-- Name: idx_cooker_analysis_scope; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_analysis_scope ON public.cooker_analysis_records USING btree (analysis_scope, created_at DESC);


--
-- Name: idx_cooker_holding_entries_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_holding_entries_open ON public.cooker_holding_entries USING btree (cooker_id, entered_at) WHERE (status = 'open'::text);


--
-- Name: idx_cooker_operation_destinations_operation_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operation_destinations_operation_id ON public.cooker_operation_destinations USING btree (cooker_operation_id);


--
-- Name: idx_cooker_operation_destinations_silo_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operation_destinations_silo_id ON public.cooker_operation_destinations USING btree (destination_silo_id);


--
-- Name: idx_cooker_operation_sources_dried_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operation_sources_dried_batch_id ON public.cooker_operation_sources USING btree (dried_plant_batch_id);


--
-- Name: idx_cooker_operation_sources_operation_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operation_sources_operation_id ON public.cooker_operation_sources USING btree (cooker_operation_id);


--
-- Name: idx_cooker_operation_sources_paddy_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operation_sources_paddy_batch_id ON public.cooker_operation_sources USING btree (paddy_batch_id);


--
-- Name: idx_cooker_operation_sources_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operation_sources_plant_batch_id ON public.cooker_operation_sources USING btree (plant_batch_id);


--
-- Name: idx_cooker_operation_sources_source_silo_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operation_sources_source_silo_id ON public.cooker_operation_sources USING btree (source_paddy_silo_id);


--
-- Name: idx_cooker_operations_cooker_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operations_cooker_id ON public.cooker_operations USING btree (cooker_id);


--
-- Name: idx_cooker_operations_dried_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operations_dried_batch_id ON public.cooker_operations USING btree (dried_plant_batch_id);


--
-- Name: idx_cooker_operations_paddy_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operations_paddy_batch_id ON public.cooker_operations USING btree (paddy_batch_id);


--
-- Name: idx_cooker_operations_source_silo_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operations_source_silo_id ON public.cooker_operations USING btree (source_paddy_silo_id);


--
-- Name: idx_cooker_operations_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_operations_status ON public.cooker_operations USING btree (status);


--
-- Name: idx_cooker_plant_batches_operation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_plant_batches_operation ON public.cooker_plant_batches USING btree (cooker_operation_id);


--
-- Name: idx_cooker_plant_batches_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_plant_batches_status ON public.cooker_plant_batches USING btree (status);


--
-- Name: idx_cooker_runs_operation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_runs_operation ON public.cooker_runs USING btree (cooker_operation_id, started_at);


--
-- Name: idx_cooker_unload_batch_operation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_unload_batch_operation ON public.cooker_unload_batches USING btree (cooker_operation_id);


--
-- Name: idx_cooker_unload_destinations_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_cooker_unload_destinations_batch ON public.cooker_unload_destinations USING btree (cooker_unload_batch_id);


--
-- Name: idx_customers_party_category; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_customers_party_category ON public.customers USING btree (party_category);


--
-- Name: idx_dried_batch_sources_cooked_source; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_batch_sources_cooked_source ON public.dried_plant_batch_sources USING btree (cooked_plant_batch_id);


--
-- Name: idx_dried_batch_sources_dried_source; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_batch_sources_dried_source ON public.dried_plant_batch_sources USING btree (dried_source_batch_id);


--
-- Name: idx_dried_batch_sources_dryer_run; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_batch_sources_dryer_run ON public.dried_plant_batch_sources USING btree (dryer_run_id);


--
-- Name: idx_dried_plant_batch_sources_composite; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batch_sources_composite ON public.dried_plant_batch_sources USING btree (dried_plant_batch_id, plant_batch_id);


--
-- Name: idx_dried_plant_batch_sources_dried_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batch_sources_dried_id ON public.dried_plant_batch_sources USING btree (dried_plant_batch_id);


--
-- Name: idx_dried_plant_batch_sources_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batch_sources_plant_batch_id ON public.dried_plant_batch_sources USING btree (plant_batch_id);


--
-- Name: idx_dried_plant_batches_batch_number; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batches_batch_number ON public.dried_plant_batches USING btree (batch_number);


--
-- Name: idx_dried_plant_batches_dryer_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batches_dryer_id ON public.dried_plant_batches USING btree (dryer_id);


--
-- Name: idx_dried_plant_batches_dryer_run_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batches_dryer_run_id ON public.dried_plant_batches USING btree (dryer_run_id);


--
-- Name: idx_dried_plant_batches_started_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batches_started_at ON public.dried_plant_batches USING btree (started_at DESC);


--
-- Name: idx_dried_plant_batches_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batches_status ON public.dried_plant_batches USING btree (status);


--
-- Name: idx_dried_plant_batches_transfer_pending_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dried_plant_batches_transfer_pending_at ON public.dried_plant_batches USING btree (transfer_pending_at);


--
-- Name: idx_dryer_holding_entries_open; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_holding_entries_open ON public.dryer_holding_entries USING btree (dryer_id, entered_at) WHERE (status = 'open'::text);


--
-- Name: idx_dryer_runs_dried_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_dried_plant_batch_id ON public.dryer_runs USING btree (dried_plant_batch_id);


--
-- Name: idx_dryer_runs_dryer_batch_run_number; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_dryer_batch_run_number ON public.dryer_runs USING btree (dryer_id, plant_batch_id, run_number);


--
-- Name: idx_dryer_runs_dryer_batch_started; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_dryer_batch_started ON public.dryer_runs USING btree (dryer_id, plant_batch_id, started_at);


--
-- Name: idx_dryer_runs_dryer_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_dryer_id ON public.dryer_runs USING btree (dryer_id);


--
-- Name: idx_dryer_runs_ended_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_ended_at ON public.dryer_runs USING btree (ended_at);


--
-- Name: idx_dryer_runs_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_plant_batch_id ON public.dryer_runs USING btree (plant_batch_id);


--
-- Name: idx_dryer_runs_run_number; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_run_number ON public.dryer_runs USING btree (run_number);


--
-- Name: idx_dryer_runs_started_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_runs_started_at ON public.dryer_runs USING btree (started_at);


--
-- Name: idx_dryer_source_allocations_plant_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_source_allocations_plant_batch ON public.dryer_source_allocations USING btree (plant_batch_id);


--
-- Name: idx_dryer_source_allocations_session; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_dryer_source_allocations_session ON public.dryer_source_allocations USING btree (drying_session_id, source_silo_id);


--
-- Name: idx_drying_events_dried_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_drying_events_dried_plant_batch_id ON public.drying_events USING btree (dried_plant_batch_id);


--
-- Name: idx_drying_events_drying_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_drying_events_drying_session_id ON public.drying_events USING btree (drying_session_id);


--
-- Name: idx_drying_events_plant_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_drying_events_plant_batch_id ON public.drying_events USING btree (plant_batch_id);


--
-- Name: idx_drying_events_process; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_drying_events_process ON public.drying_events USING btree (process);


--
-- Name: idx_drying_events_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_drying_events_status ON public.drying_events USING btree (status);


--
-- Name: idx_drying_events_variety; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_drying_events_variety ON public.drying_events USING btree (variety);


--
-- Name: idx_expenses_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_expenses_batch_id ON public.expenses USING btree (batch_id);


--
-- Name: idx_expenses_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_expenses_party_id ON public.expenses USING btree (party_id);


--
-- Name: idx_godown_lot_inventory_godown_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_godown_lot_inventory_godown_id ON public.godown_lot_inventory USING btree (godown_id);


--
-- Name: idx_godown_lot_inventory_lot_number; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_godown_lot_inventory_lot_number ON public.godown_lot_inventory USING btree (lot_number);


--
-- Name: idx_holdings_batch_number; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_holdings_batch_number ON public.holdings USING btree (batch_number);


--
-- Name: idx_holdings_current_location_load_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_holdings_current_location_load_time ON public.holdings USING btree (current_location_id, load_time);


--
-- Name: idx_input_batch_timeline_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_input_batch_timeline_created_at ON public.input_batch_timeline USING btree (created_at DESC);


--
-- Name: idx_input_batch_timeline_issued_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_input_batch_timeline_issued_id ON public.input_batch_timeline USING btree (paddy_issued_id, created_at DESC);


--
-- Name: idx_mill_analysis_transfer; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_mill_analysis_transfer ON public.mill_analysis_records USING btree (mill_transfer_id, created_at DESC);


--
-- Name: idx_mill_transfers_source_silo; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_mill_transfers_source_silo ON public.mill_transfers USING btree (source_silo_id);


--
-- Name: idx_mill_transfers_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_mill_transfers_status ON public.mill_transfers USING btree (status);


--
-- Name: idx_movements_holding_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_movements_holding_id ON public.holding_movements USING btree (holding_id);


--
-- Name: idx_movements_time; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_movements_time ON public.holding_movements USING btree (movement_time DESC);


--
-- Name: idx_paddy_batches_owner_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_batches_owner_party_id ON public.paddy_batches USING btree (owner_party_id);


--
-- Name: idx_paddy_batches_production_request; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_batches_production_request ON public.paddy_batches USING btree (production_request_date);


--
-- Name: idx_paddy_intakes_batti_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_intakes_batti_id ON public.paddy_intakes USING btree (batti_id);


--
-- Name: idx_paddy_intakes_paddy_silo_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_intakes_paddy_silo_id ON public.paddy_intakes USING btree (paddy_silo_id);


--
-- Name: idx_paddy_issued_auto_issued; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_issued_auto_issued ON public.paddy_issued_for_production USING btree (auto_issued);


--
-- Name: idx_paddy_issued_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_issued_batch_id ON public.paddy_issued_for_production USING btree (batch_id);


--
-- Name: idx_paddy_issued_drying_event; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_issued_drying_event ON public.paddy_issued_for_production USING btree (drying_event_id);


--
-- Name: idx_paddy_issued_is_reversed; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_paddy_issued_is_reversed ON public.paddy_issued_for_production USING btree (is_reversed);


--
-- Name: idx_parties_default_collection_category; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_parties_default_collection_category ON public.parties USING btree (default_collection_category);


--
-- Name: idx_pending_issue_activity_by_session; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pending_issue_activity_by_session ON public.pending_issue_activity_states USING btree (drying_session_id);


--
-- Name: idx_pending_issue_activity_by_storage_place; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_pending_issue_activity_by_storage_place ON public.pending_issue_activity_states USING btree (storage_place_id);


--
-- Name: idx_plant_batch_source_allocations_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_plant_batch_source_allocations_batch ON public.plant_batch_source_allocations USING btree (plant_batch_id, created_at);


--
-- Name: idx_plant_batch_source_allocations_source; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_plant_batch_source_allocations_source ON public.plant_batch_source_allocations USING btree (source_silo_id, source_batch_id);


--
-- Name: idx_polishing_batch_destinations_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_batch_destinations_batch_id ON public.polishing_batch_destinations USING btree (polishing_batch_id);


--
-- Name: idx_polishing_batch_destinations_final_rice_silo_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_batch_destinations_final_rice_silo_id ON public.polishing_batch_destinations USING btree (final_rice_silo_id);


--
-- Name: idx_polishing_batch_destinations_remaining_qty; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_batch_destinations_remaining_qty ON public.polishing_batch_destinations USING btree (remaining_qty_qtl);


--
-- Name: idx_polishing_batch_polishers_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_batch_polishers_batch_id ON public.polishing_batch_polishers USING btree (polishing_batch_id);


--
-- Name: idx_polishing_batch_polishers_polisher_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_batch_polishers_polisher_id ON public.polishing_batch_polishers USING btree (polisher_id);


--
-- Name: idx_polishing_batches_rice_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_batches_rice_batch_id ON public.polishing_batches USING btree (rice_batch_id);


--
-- Name: idx_polishing_batches_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_batches_status ON public.polishing_batches USING btree (status);


--
-- Name: idx_polishing_runs_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_runs_batch_id ON public.polishing_runs USING btree (polishing_batch_id);


--
-- Name: idx_polishing_runs_rice_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_polishing_runs_rice_batch_id ON public.polishing_runs USING btree (rice_batch_id);


--
-- Name: idx_process_cycle_history_lineage; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_process_cycle_history_lineage ON public.process_cycle_history USING btree (lineage_key, cycle_number, started_at);


--
-- Name: idx_process_cycle_history_physical_place; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_process_cycle_history_physical_place ON public.process_cycle_history USING btree (physical_place_id, cycle_number, started_at);


--
-- Name: idx_rice_batches_mill_issued_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_rice_batches_mill_issued_id ON public.rice_batches USING btree (mill_issued_id);


--
-- Name: idx_rice_batches_rice_silo_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_rice_batches_rice_silo_id ON public.rice_batches USING btree (rice_silo_id);


--
-- Name: idx_sales_party_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_sales_party_id ON public.sales USING btree (party_id);


--
-- Name: idx_storage_activity_events_destination_place; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_activity_events_destination_place ON public.storage_activity_events USING btree (destination_place_id, event_at DESC);


--
-- Name: idx_storage_activity_events_latest_place; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_activity_events_latest_place ON public.storage_activity_events USING btree (physical_place_id, event_at DESC, created_at DESC, id DESC);


--
-- Name: idx_storage_activity_events_operation; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_activity_events_operation ON public.storage_activity_events USING btree (workflow_type, workflow_id);


--
-- Name: idx_storage_activity_events_source_place; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_activity_events_source_place ON public.storage_activity_events USING btree (source_place_id, event_at DESC);


--
-- Name: idx_storage_location_locks_workflow; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_location_locks_workflow ON public.storage_location_locks USING btree (workflow_type, workflow_id);


--
-- Name: idx_storage_places_dryer_operating_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_places_dryer_operating_status ON public.storage_places USING btree (dryer_operating_status);


--
-- Name: idx_storage_places_drying_completed_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_places_drying_completed_at ON public.storage_places USING btree (drying_completed_at);


--
-- Name: idx_storage_places_drying_session_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_places_drying_session_id ON public.storage_places USING btree (drying_session_id);


--
-- Name: idx_storage_places_drying_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_places_drying_status ON public.storage_places USING btree (drying_status);


--
-- Name: idx_storage_places_unloading_qty; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX idx_storage_places_unloading_qty ON public.storage_places USING btree (unloading_qty);


--
-- Name: interest_calculations_loan_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX interest_calculations_loan_idx ON public.interest_calculations USING btree (loan_id, due_date DESC);


--
-- Name: paddy_production_issues_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX paddy_production_issues_batch_idx ON public.paddy_production_issues USING btree (batch_id, created_at DESC);


--
-- Name: polishing_runs_process_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX polishing_runs_process_date_idx ON public.polishing_runs USING btree (process_date);


--
-- Name: polishing_runs_production_run_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX polishing_runs_production_run_id_idx ON public.polishing_runs USING btree (production_run_id);


--
-- Name: polishing_runs_rice_silo_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX polishing_runs_rice_silo_id_idx ON public.polishing_runs USING btree (rice_silo_id);


--
-- Name: polishing_runs_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX polishing_runs_user_id_idx ON public.polishing_runs USING btree (user_id);


--
-- Name: push_subscriptions_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX push_subscriptions_user_id_idx ON public.push_subscriptions USING btree (user_id);


--
-- Name: rice_sales_party_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX rice_sales_party_id_idx ON public.rice_sales USING btree (party_id);


--
-- Name: rice_sales_production_run_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX rice_sales_production_run_id_idx ON public.rice_sales USING btree (production_run_id);


--
-- Name: rice_sales_sale_date_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX rice_sales_sale_date_idx ON public.rice_sales USING btree (sale_date);


--
-- Name: rice_sales_user_id_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX rice_sales_user_id_idx ON public.rice_sales USING btree (user_id);


--
-- Name: sales_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sales_batch_idx ON public.sales USING btree (batch_id);


--
-- Name: sp_batch_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX sp_batch_idx ON public.supplier_payments USING btree (batch_id);


--
-- Name: transaction_audit_actor_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX transaction_audit_actor_idx ON public.transaction_audit_log USING btree (actor_id, created_at DESC);


--
-- Name: transaction_audit_record_idx; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX transaction_audit_record_idx ON public.transaction_audit_log USING btree (record_type, record_id, created_at DESC);


--
-- Name: uq_cooker_holding_entries_open_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_cooker_holding_entries_open_batch ON public.cooker_holding_entries USING btree (cooker_id, plant_batch_id) WHERE (status = 'open'::text);


--
-- Name: uq_dryer_holding_entries_open_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_dryer_holding_entries_open_batch ON public.dryer_holding_entries USING btree (dryer_id, plant_batch_id) WHERE (status = 'open'::text);


--
-- Name: uq_plant_batches_allocation_identity; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX uq_plant_batches_allocation_identity ON public.plant_batches USING btree (allocation_identity_key) WHERE (allocation_identity_key IS NOT NULL);


--
-- Name: active_unload_batches active_unload_batch_activity_events; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER active_unload_batch_activity_events AFTER UPDATE OF status ON public.active_unload_batches FOR EACH ROW EXECUTE FUNCTION public.write_completed_dryer_transfer_activity_events();


--
-- Name: collections audit_collection_del; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_collection_del AFTER DELETE ON public.collections FOR EACH ROW EXECUTE FUNCTION public.tr_audit_collection();


--
-- Name: collections audit_collection_ins; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_collection_ins AFTER INSERT ON public.collections FOR EACH ROW EXECUTE FUNCTION public.tr_audit_collection();


--
-- Name: collections audit_collection_upd; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_collection_upd AFTER UPDATE ON public.collections FOR EACH ROW EXECUTE FUNCTION public.tr_audit_collection();


--
-- Name: expenses audit_expense_del; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_expense_del AFTER DELETE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.tr_audit_expense();


--
-- Name: expenses audit_expense_ins; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_expense_ins AFTER INSERT ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.tr_audit_expense();


--
-- Name: expenses audit_expense_upd; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_expense_upd AFTER UPDATE ON public.expenses FOR EACH ROW EXECUTE FUNCTION public.tr_audit_expense();


--
-- Name: loans audit_loan_del; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_loan_del AFTER DELETE ON public.loans FOR EACH ROW EXECUTE FUNCTION public.tr_audit_loan();


--
-- Name: loans audit_loan_ins; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_loan_ins AFTER INSERT ON public.loans FOR EACH ROW EXECUTE FUNCTION public.tr_audit_loan();


--
-- Name: loans audit_loan_upd; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_loan_upd AFTER UPDATE ON public.loans FOR EACH ROW EXECUTE FUNCTION public.tr_audit_loan();


--
-- Name: parties audit_party_ins; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_party_ins BEFORE INSERT ON public.parties FOR EACH ROW EXECUTE FUNCTION public.tr_audit_party();


--
-- Name: parties audit_party_upd; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_party_upd BEFORE UPDATE ON public.parties FOR EACH ROW EXECUTE FUNCTION public.tr_audit_party();


--
-- Name: sales audit_sale_del; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_sale_del AFTER DELETE ON public.sales FOR EACH ROW EXECUTE FUNCTION public.tr_audit_sale();


--
-- Name: sales audit_sale_ins; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_sale_ins AFTER INSERT ON public.sales FOR EACH ROW EXECUTE FUNCTION public.tr_audit_sale();


--
-- Name: sales audit_sale_upd; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_sale_upd AFTER UPDATE ON public.sales FOR EACH ROW EXECUTE FUNCTION public.tr_audit_sale();


--
-- Name: paddy_batches batch_audit_del; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER batch_audit_del AFTER DELETE ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.tr_audit_batch();


--
-- Name: paddy_batches batch_audit_ins; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER batch_audit_ins AFTER INSERT ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.tr_audit_batch();


--
-- Name: paddy_intakes batch_audit_intake; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER batch_audit_intake AFTER INSERT ON public.paddy_intakes FOR EACH ROW EXECUTE FUNCTION public.tr_audit_intake();


--
-- Name: procurements batch_audit_proc; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER batch_audit_proc AFTER INSERT ON public.procurements FOR EACH ROW EXECUTE FUNCTION public.tr_audit_proc();


--
-- Name: production_runs batch_audit_prod; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER batch_audit_prod AFTER INSERT ON public.production_runs FOR EACH ROW EXECUTE FUNCTION public.tr_audit_prod();


--
-- Name: paddy_batches batch_audit_upd; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER batch_audit_upd AFTER UPDATE ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.tr_audit_batch();


--
-- Name: dried_plant_batches reconcile_dryer_after_dried_batch_change; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER reconcile_dryer_after_dried_batch_change AFTER INSERT OR UPDATE OF total_quantity, unloaded_quantity, remaining_quantity ON public.dried_plant_batches FOR EACH ROW EXECUTE FUNCTION public.trg_reconcile_dryer_after_dried_batch_change();


--
-- Name: storage_places storage_place_lifecycle_timestamps; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER storage_place_lifecycle_timestamps BEFORE UPDATE OF activity_status, loading_started_at ON public.storage_places FOR EACH ROW EXECUTE FUNCTION public.set_storage_place_lifecycle_timestamps();


--
-- Name: production_runs tr_audit_prod_update; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tr_audit_prod_update AFTER UPDATE ON public.production_runs FOR EACH ROW EXECUTE FUNCTION public.tr_audit_prod_update();


--
-- Name: sales tr_audit_sale; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tr_audit_sale AFTER INSERT ON public.sales FOR EACH ROW WHEN ((new.batch_id IS NOT NULL)) EXECUTE FUNCTION public.tr_audit_sale();


--
-- Name: production_runs tr_log_production_run_add; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER tr_log_production_run_add AFTER INSERT ON public.production_runs FOR EACH ROW WHEN ((new.paddy_issued_for_production_id IS NOT NULL)) EXECUTE FUNCTION public.tr_log_production_run_added();


--
-- Name: paddy_batches trg_b_u; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_b_u BEFORE UPDATE ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();


--
-- Name: paddy_batches trg_batch_inv; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_batch_inv AFTER INSERT ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.batch_add_inv();


--
-- Name: paddy_batches trg_batch_oblig; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_batch_oblig AFTER INSERT ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.create_govt_obligation_for_batch();


--
-- Name: paddy_batches trg_batch_upd; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_batch_upd AFTER UPDATE ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.batch_update_inv();


--
-- Name: customers trg_c_u; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_c_u BEFORE UPDATE ON public.customers FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();


--
-- Name: collections trg_coll; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_coll AFTER INSERT ON public.collections FOR EACH ROW EXECUTE FUNCTION public.coll_apply();


--
-- Name: cooked_plant_batches trg_copy_cooker_batch_source_lineage; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_copy_cooker_batch_source_lineage AFTER INSERT ON public.cooked_plant_batches FOR EACH ROW EXECUTE FUNCTION public.copy_cooker_batch_source_lineage();


--
-- Name: dried_plant_batches trg_dried_batch_remaining_qty; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_dried_batch_remaining_qty BEFORE INSERT OR UPDATE ON public.dried_plant_batches FOR EACH ROW EXECUTE FUNCTION public.update_dried_batch_remaining_quantity();


--
-- Name: dryer_runs trg_dryer_runs_plant_batch; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_dryer_runs_plant_batch BEFORE INSERT OR UPDATE OF dryer_id, plant_batch_id ON public.dryer_runs FOR EACH ROW EXECUTE FUNCTION public.set_dryer_run_plant_batch_id();


--
-- Name: cooker_operations trg_guard_cooker_destination_metadata; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_guard_cooker_destination_metadata BEFORE INSERT ON public.cooker_operations FOR EACH ROW EXECUTE FUNCTION public.guard_cooker_destination_metadata();


--
-- Name: drying_events trg_guard_direct_dryer_unload_locations; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_guard_direct_dryer_unload_locations BEFORE INSERT ON public.drying_events FOR EACH ROW EXECUTE FUNCTION public.guard_direct_dryer_unload_locations();


--
-- Name: paddy_intakes trg_guard_intake_storage_locations; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_guard_intake_storage_locations BEFORE UPDATE OF unload_completed_at ON public.paddy_intakes FOR EACH ROW EXECUTE FUNCTION public.guard_intake_storage_locations();


--
-- Name: drying_events trg_link_dryer_unload_event_to_dried_batch; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_link_dryer_unload_event_to_dried_batch BEFORE INSERT ON public.drying_events FOR EACH ROW EXECUTE FUNCTION public.link_dryer_unload_event_to_dried_batch();


--
-- Name: loans trg_loans_u; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_loans_u BEFORE UPDATE ON public.loans FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();


--
-- Name: active_unload_destinations trg_lock_active_unload_destination; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_lock_active_unload_destination AFTER INSERT ON public.active_unload_destinations FOR EACH ROW EXECUTE FUNCTION public.lock_active_unload_destination();


--
-- Name: cooker_operation_sources trg_lock_cooker_operation_source; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_lock_cooker_operation_source AFTER INSERT ON public.cooker_operation_sources FOR EACH ROW EXECUTE FUNCTION public.lock_cooker_operation_source();


--
-- Name: cooker_unload_destinations trg_lock_cooker_unload_destination; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_lock_cooker_unload_destination AFTER INSERT ON public.cooker_unload_destinations FOR EACH ROW EXECUTE FUNCTION public.lock_cooker_unload_destination();


--
-- Name: parties trg_parties_u; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_parties_u BEFORE UPDATE ON public.parties FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();


--
-- Name: polishing_batches trg_pb_u; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pb_u BEFORE UPDATE ON public.polishing_batches FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();


--
-- Name: procurements trg_pr_out; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_pr_out AFTER INSERT ON public.procurements FOR EACH ROW EXECUTE FUNCTION public.proc_outstanding();


--
-- Name: production_runs trg_prod_apply; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_prod_apply AFTER INSERT ON public.production_runs FOR EACH ROW EXECUTE FUNCTION public.prod_apply();


--
-- Name: rice_batches trg_rb_u; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_rb_u BEFORE UPDATE ON public.rice_batches FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();


--
-- Name: cooker_runs trg_record_cooker_process_cycle; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_record_cooker_process_cycle AFTER INSERT ON public.cooker_runs FOR EACH ROW EXECUTE FUNCTION public.record_cooker_process_cycle();


--
-- Name: dryer_runs trg_record_dryer_process_cycle; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_record_dryer_process_cycle AFTER INSERT ON public.dryer_runs FOR EACH ROW EXECUTE FUNCTION public.record_dryer_process_cycle();


--
-- Name: paddy_batches trg_record_intake_process_activity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_record_intake_process_activity AFTER UPDATE OF process ON public.paddy_batches FOR EACH ROW EXECUTE FUNCTION public.record_intake_process_activity();


--
-- Name: production_runs trg_record_issue_to_production_activity_event; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_record_issue_to_production_activity_event AFTER INSERT ON public.production_runs FOR EACH ROW WHEN ((new.paddy_silo_id IS NOT NULL)) EXECUTE FUNCTION public.record_issue_to_production_activity_event();


--
-- Name: suppliers trg_s_u; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_s_u BEFORE UPDATE ON public.suppliers FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at();


--
-- Name: sales trg_sales_apply; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sales_apply AFTER INSERT ON public.sales FOR EACH ROW EXECUTE FUNCTION public.sales_apply();


--
-- Name: supplier_payments trg_sp; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sp AFTER INSERT ON public.supplier_payments FOR EACH ROW EXECUTE FUNCTION public.sp_apply();


--
-- Name: active_unload_batches trg_sync_active_unload_storage_lock; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_active_unload_storage_lock AFTER INSERT OR UPDATE OF status ON public.active_unload_batches FOR EACH ROW EXECUTE FUNCTION public.sync_active_unload_storage_lock();


--
-- Name: active_unload_batches trg_sync_completed_dryer_unload_metadata; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_completed_dryer_unload_metadata AFTER UPDATE OF status ON public.active_unload_batches FOR EACH ROW EXECUTE FUNCTION public.sync_completed_dryer_unload_metadata();


--
-- Name: cooker_operation_sources trg_sync_cooker_allocation_lineage; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_cooker_allocation_lineage AFTER INSERT OR UPDATE OF plant_batch_id ON public.cooker_operation_sources FOR EACH ROW EXECUTE FUNCTION public.sync_cooker_allocation_lineage();


--
-- Name: cooker_operations trg_sync_cooker_issue_destination_activity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_cooker_issue_destination_activity AFTER INSERT ON public.cooker_operations FOR EACH ROW WHEN (((new.status = 'issued'::text) AND (new.transfer_completed_at IS NULL))) EXECUTE FUNCTION public.sync_cooker_issue_destination_activity();


--
-- Name: cooker_operation_sources trg_sync_cooker_issue_source_activity; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_cooker_issue_source_activity AFTER INSERT ON public.cooker_operation_sources FOR EACH ROW EXECUTE FUNCTION public.sync_cooker_issue_source_activity();


--
-- Name: cooker_operations trg_sync_cooker_operation_storage_lock; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_cooker_operation_storage_lock AFTER INSERT OR UPDATE OF transfer_completed_at ON public.cooker_operations FOR EACH ROW EXECUTE FUNCTION public.sync_cooker_operation_storage_lock();


--
-- Name: cooker_runs trg_sync_cooker_process_cycle_end; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_cooker_process_cycle_end AFTER UPDATE OF ended_at ON public.cooker_runs FOR EACH ROW EXECUTE FUNCTION public.sync_process_cycle_history_end();


--
-- Name: cooker_unload_batches trg_sync_cooker_unload_storage_lock; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_cooker_unload_storage_lock AFTER INSERT OR UPDATE OF status ON public.cooker_unload_batches FOR EACH ROW EXECUTE FUNCTION public.sync_cooker_unload_storage_lock();


--
-- Name: dryer_runs trg_sync_dryer_process_cycle_end; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_dryer_process_cycle_end AFTER UPDATE OF ended_at ON public.dryer_runs FOR EACH ROW EXECUTE FUNCTION public.sync_process_cycle_history_end();


--
-- Name: drying_events trg_sync_dryer_unload_silo_metadata; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_dryer_unload_silo_metadata AFTER INSERT OR UPDATE OF status, process, variety, unload_silo_id ON public.drying_events FOR EACH ROW EXECUTE FUNCTION public.sync_dryer_unload_silo_metadata();


--
-- Name: drying_events trg_sync_drying_event_storage_lock; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_sync_drying_event_storage_lock AFTER INSERT OR UPDATE OF status ON public.drying_events FOR EACH ROW EXECUTE FUNCTION public.sync_drying_event_storage_lock();


--
-- Name: production_runs trg_update_issued_used_qty; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER trg_update_issued_used_qty AFTER INSERT ON public.production_runs FOR EACH ROW WHEN ((new.paddy_issued_for_production_id IS NOT NULL)) EXECUTE FUNCTION public.update_issued_used_qty();


--
-- Name: active_unload_batches active_unload_batches_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_unload_batches
    ADD CONSTRAINT active_unload_batches_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE CASCADE;


--
-- Name: active_unload_batches active_unload_batches_dryer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_unload_batches
    ADD CONSTRAINT active_unload_batches_dryer_id_fkey FOREIGN KEY (dryer_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: active_unload_destinations active_unload_destinations_active_unload_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_unload_destinations
    ADD CONSTRAINT active_unload_destinations_active_unload_batch_id_fkey FOREIGN KEY (active_unload_batch_id) REFERENCES public.active_unload_batches(id) ON DELETE CASCADE;


--
-- Name: active_unload_destinations active_unload_destinations_target_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_unload_destinations
    ADD CONSTRAINT active_unload_destinations_target_silo_id_fkey FOREIGN KEY (target_silo_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: analysis_records analysis_records_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_records
    ADD CONSTRAINT analysis_records_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: analysis_records analysis_records_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_records
    ADD CONSTRAINT analysis_records_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE SET NULL;


--
-- Name: analysis_records analysis_records_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_records
    ADD CONSTRAINT analysis_records_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE SET NULL;


--
-- Name: analysis_records analysis_records_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.analysis_records
    ADD CONSTRAINT analysis_records_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: batch_audit_log batch_audit_log_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.batch_audit_log
    ADD CONSTRAINT batch_audit_log_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE CASCADE;


--
-- Name: collections collections_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE SET NULL;


--
-- Name: collections collections_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: collections collections_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id);


--
-- Name: collections collections_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.collections
    ADD CONSTRAINT collections_party_id_fkey FOREIGN KEY (party_id) REFERENCES public.parties(id) ON DELETE SET NULL;


--
-- Name: cooked_plant_batch_sources cooked_plant_batch_sources_cooked_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batch_sources
    ADD CONSTRAINT cooked_plant_batch_sources_cooked_plant_batch_id_fkey FOREIGN KEY (cooked_plant_batch_id) REFERENCES public.cooked_plant_batches(id) ON DELETE CASCADE;


--
-- Name: cooked_plant_batch_sources cooked_plant_batch_sources_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batch_sources
    ADD CONSTRAINT cooked_plant_batch_sources_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE RESTRICT;


--
-- Name: cooked_plant_batch_sources cooked_plant_batch_sources_paddy_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batch_sources
    ADD CONSTRAINT cooked_plant_batch_sources_paddy_batch_id_fkey FOREIGN KEY (paddy_batch_id) REFERENCES public.paddy_batches(id) ON DELETE RESTRICT;


--
-- Name: cooked_plant_batch_sources cooked_plant_batch_sources_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batch_sources
    ADD CONSTRAINT cooked_plant_batch_sources_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE RESTRICT;


--
-- Name: cooked_plant_batch_sources cooked_plant_batch_sources_source_paddy_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batch_sources
    ADD CONSTRAINT cooked_plant_batch_sources_source_paddy_silo_id_fkey FOREIGN KEY (source_paddy_silo_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: cooked_plant_batches cooked_plant_batches_cooker_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batches
    ADD CONSTRAINT cooked_plant_batches_cooker_operation_id_fkey FOREIGN KEY (cooker_operation_id) REFERENCES public.cooker_operations(id) ON DELETE RESTRICT;


--
-- Name: cooked_plant_batches cooked_plant_batches_cooker_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batches
    ADD CONSTRAINT cooked_plant_batches_cooker_plant_batch_id_fkey FOREIGN KEY (cooker_plant_batch_id) REFERENCES public.cooker_plant_batches(id) ON DELETE SET NULL;


--
-- Name: cooked_plant_batches cooked_plant_batches_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batches
    ADD CONSTRAINT cooked_plant_batches_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE RESTRICT;


--
-- Name: cooked_plant_batches cooked_plant_batches_paddy_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooked_plant_batches
    ADD CONSTRAINT cooked_plant_batches_paddy_batch_id_fkey FOREIGN KEY (paddy_batch_id) REFERENCES public.paddy_batches(id) ON DELETE RESTRICT;


--
-- Name: cooker_analysis_records cooker_analysis_records_cooked_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_analysis_records
    ADD CONSTRAINT cooker_analysis_records_cooked_plant_batch_id_fkey FOREIGN KEY (cooked_plant_batch_id) REFERENCES public.cooked_plant_batches(id) ON DELETE CASCADE;


--
-- Name: cooker_analysis_records cooker_analysis_records_cooker_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_analysis_records
    ADD CONSTRAINT cooker_analysis_records_cooker_operation_id_fkey FOREIGN KEY (cooker_operation_id) REFERENCES public.cooker_operations(id) ON DELETE CASCADE;


--
-- Name: cooker_analysis_records cooker_analysis_records_cooker_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_analysis_records
    ADD CONSTRAINT cooker_analysis_records_cooker_plant_batch_id_fkey FOREIGN KEY (cooker_plant_batch_id) REFERENCES public.cooker_plant_batches(id) ON DELETE CASCADE;


--
-- Name: cooker_analysis_records cooker_analysis_records_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_analysis_records
    ADD CONSTRAINT cooker_analysis_records_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: cooker_holding_entries cooker_holding_entries_cooker_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_holding_entries
    ADD CONSTRAINT cooker_holding_entries_cooker_id_fkey FOREIGN KEY (cooker_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: cooker_holding_entries cooker_holding_entries_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_holding_entries
    ADD CONSTRAINT cooker_holding_entries_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE RESTRICT;


--
-- Name: cooker_operation_destinations cooker_operation_destinations_cooker_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_destinations
    ADD CONSTRAINT cooker_operation_destinations_cooker_operation_id_fkey FOREIGN KEY (cooker_operation_id) REFERENCES public.cooker_operations(id) ON DELETE CASCADE;


--
-- Name: cooker_operation_destinations cooker_operation_destinations_destination_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_destinations
    ADD CONSTRAINT cooker_operation_destinations_destination_silo_id_fkey FOREIGN KEY (destination_silo_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: cooker_operation_sources cooker_operation_sources_cooker_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_sources
    ADD CONSTRAINT cooker_operation_sources_cooker_operation_id_fkey FOREIGN KEY (cooker_operation_id) REFERENCES public.cooker_operations(id) ON DELETE CASCADE;


--
-- Name: cooker_operation_sources cooker_operation_sources_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_sources
    ADD CONSTRAINT cooker_operation_sources_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE RESTRICT;


--
-- Name: cooker_operation_sources cooker_operation_sources_paddy_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_sources
    ADD CONSTRAINT cooker_operation_sources_paddy_batch_id_fkey FOREIGN KEY (paddy_batch_id) REFERENCES public.paddy_batches(id) ON DELETE RESTRICT;


--
-- Name: cooker_operation_sources cooker_operation_sources_paddy_issued_for_production_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_sources
    ADD CONSTRAINT cooker_operation_sources_paddy_issued_for_production_id_fkey FOREIGN KEY (paddy_issued_for_production_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE SET NULL;


--
-- Name: cooker_operation_sources cooker_operation_sources_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_sources
    ADD CONSTRAINT cooker_operation_sources_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE RESTRICT;


--
-- Name: cooker_operation_sources cooker_operation_sources_source_paddy_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operation_sources
    ADD CONSTRAINT cooker_operation_sources_source_paddy_silo_id_fkey FOREIGN KEY (source_paddy_silo_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: cooker_operations cooker_operations_cooker_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operations
    ADD CONSTRAINT cooker_operations_cooker_id_fkey FOREIGN KEY (cooker_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: cooker_operations cooker_operations_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operations
    ADD CONSTRAINT cooker_operations_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE RESTRICT;


--
-- Name: cooker_operations cooker_operations_paddy_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operations
    ADD CONSTRAINT cooker_operations_paddy_batch_id_fkey FOREIGN KEY (paddy_batch_id) REFERENCES public.paddy_batches(id) ON DELETE RESTRICT;


--
-- Name: cooker_operations cooker_operations_paddy_issued_for_production_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operations
    ADD CONSTRAINT cooker_operations_paddy_issued_for_production_id_fkey FOREIGN KEY (paddy_issued_for_production_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE SET NULL;


--
-- Name: cooker_operations cooker_operations_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operations
    ADD CONSTRAINT cooker_operations_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE SET NULL;


--
-- Name: cooker_operations cooker_operations_source_paddy_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_operations
    ADD CONSTRAINT cooker_operations_source_paddy_silo_id_fkey FOREIGN KEY (source_paddy_silo_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: cooker_plant_batches cooker_plant_batches_cooker_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_plant_batches
    ADD CONSTRAINT cooker_plant_batches_cooker_operation_id_fkey FOREIGN KEY (cooker_operation_id) REFERENCES public.cooker_operations(id) ON DELETE CASCADE;


--
-- Name: cooker_runs cooker_runs_cooker_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_runs
    ADD CONSTRAINT cooker_runs_cooker_operation_id_fkey FOREIGN KEY (cooker_operation_id) REFERENCES public.cooker_operations(id) ON DELETE CASCADE;


--
-- Name: cooker_unload_batches cooker_unload_batches_cooked_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_unload_batches
    ADD CONSTRAINT cooker_unload_batches_cooked_plant_batch_id_fkey FOREIGN KEY (cooked_plant_batch_id) REFERENCES public.cooked_plant_batches(id) ON DELETE CASCADE;


--
-- Name: cooker_unload_batches cooker_unload_batches_cooker_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_unload_batches
    ADD CONSTRAINT cooker_unload_batches_cooker_id_fkey FOREIGN KEY (cooker_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: cooker_unload_batches cooker_unload_batches_cooker_operation_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_unload_batches
    ADD CONSTRAINT cooker_unload_batches_cooker_operation_id_fkey FOREIGN KEY (cooker_operation_id) REFERENCES public.cooker_operations(id) ON DELETE CASCADE;


--
-- Name: cooker_unload_destinations cooker_unload_destinations_cooker_unload_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_unload_destinations
    ADD CONSTRAINT cooker_unload_destinations_cooker_unload_batch_id_fkey FOREIGN KEY (cooker_unload_batch_id) REFERENCES public.cooker_unload_batches(id) ON DELETE CASCADE;


--
-- Name: cooker_unload_destinations cooker_unload_destinations_target_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cooker_unload_destinations
    ADD CONSTRAINT cooker_unload_destinations_target_silo_id_fkey FOREIGN KEY (target_silo_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: dried_plant_batch_sources dried_plant_batch_sources_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batch_sources
    ADD CONSTRAINT dried_plant_batch_sources_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE CASCADE;


--
-- Name: dried_plant_batch_sources dried_plant_batch_sources_dryer_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batch_sources
    ADD CONSTRAINT dried_plant_batch_sources_dryer_run_id_fkey FOREIGN KEY (dryer_run_id) REFERENCES public.dryer_runs(id) ON DELETE CASCADE;


--
-- Name: dried_plant_batch_sources dried_plant_batch_sources_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batch_sources
    ADD CONSTRAINT dried_plant_batch_sources_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE CASCADE;


--
-- Name: dried_plant_batches dried_plant_batches_dryer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batches
    ADD CONSTRAINT dried_plant_batches_dryer_id_fkey FOREIGN KEY (dryer_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: dried_plant_batches dried_plant_batches_dryer_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dried_plant_batches
    ADD CONSTRAINT dried_plant_batches_dryer_run_id_fkey FOREIGN KEY (dryer_run_id) REFERENCES public.dryer_runs(id) ON DELETE SET NULL;


--
-- Name: dryer_holding_entries dryer_holding_entries_dryer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_holding_entries
    ADD CONSTRAINT dryer_holding_entries_dryer_id_fkey FOREIGN KEY (dryer_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: dryer_holding_entries dryer_holding_entries_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_holding_entries
    ADD CONSTRAINT dryer_holding_entries_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE RESTRICT;


--
-- Name: dryer_runs dryer_runs_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_runs
    ADD CONSTRAINT dryer_runs_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE SET NULL;


--
-- Name: dryer_runs dryer_runs_dryer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_runs
    ADD CONSTRAINT dryer_runs_dryer_id_fkey FOREIGN KEY (dryer_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: dryer_runs dryer_runs_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_runs
    ADD CONSTRAINT dryer_runs_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE SET NULL;


--
-- Name: dryer_source_allocations dryer_source_allocations_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dryer_source_allocations
    ADD CONSTRAINT dryer_source_allocations_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE RESTRICT;


--
-- Name: drying_events drying_events_dried_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drying_events
    ADD CONSTRAINT drying_events_dried_plant_batch_id_fkey FOREIGN KEY (dried_plant_batch_id) REFERENCES public.dried_plant_batches(id) ON DELETE SET NULL;


--
-- Name: drying_events drying_events_dryer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drying_events
    ADD CONSTRAINT drying_events_dryer_id_fkey FOREIGN KEY (dryer_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: drying_events drying_events_paddy_issued_for_production_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drying_events
    ADD CONSTRAINT drying_events_paddy_issued_for_production_id_fkey FOREIGN KEY (paddy_issued_for_production_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE SET NULL;


--
-- Name: drying_events drying_events_paddy_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drying_events
    ADD CONSTRAINT drying_events_paddy_silo_id_fkey FOREIGN KEY (paddy_silo_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: drying_events drying_events_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drying_events
    ADD CONSTRAINT drying_events_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE SET NULL;


--
-- Name: drying_events drying_events_unload_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.drying_events
    ADD CONSTRAINT drying_events_unload_silo_id_fkey FOREIGN KEY (unload_silo_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: expenses expenses_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT expenses_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE SET NULL;


--
-- Name: expenses expenses_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT expenses_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: expenses expenses_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.expenses
    ADD CONSTRAINT expenses_party_id_fkey FOREIGN KEY (party_id) REFERENCES public.parties(id) ON DELETE SET NULL;


--
-- Name: pending_issue_activity_states fk_storage_place; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.pending_issue_activity_states
    ADD CONSTRAINT fk_storage_place FOREIGN KEY (storage_place_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: godown_lot_inventory godown_lot_inventory_godown_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.godown_lot_inventory
    ADD CONSTRAINT godown_lot_inventory_godown_id_fkey FOREIGN KEY (godown_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: godown_lots godown_lots_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.godown_lots
    ADD CONSTRAINT godown_lots_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE SET NULL;


--
-- Name: godown_lots godown_lots_source_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.godown_lots
    ADD CONSTRAINT godown_lots_source_event_id_fkey FOREIGN KEY (source_event_id) REFERENCES public.drying_events(id) ON DELETE SET NULL;


--
-- Name: godown_lots godown_lots_storage_place_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.godown_lots
    ADD CONSTRAINT godown_lots_storage_place_id_fkey FOREIGN KEY (storage_place_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: govt_obligations govt_obligations_agency_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.govt_obligations
    ADD CONSTRAINT govt_obligations_agency_id_fkey FOREIGN KEY (agency_id) REFERENCES public.govt_agencies(id);


--
-- Name: govt_obligations govt_obligations_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.govt_obligations
    ADD CONSTRAINT govt_obligations_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id);


--
-- Name: holding_movements holding_movements_holding_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.holding_movements
    ADD CONSTRAINT holding_movements_holding_id_fkey FOREIGN KEY (holding_id) REFERENCES public.holdings(id) ON DELETE CASCADE;


--
-- Name: input_batch_timeline input_batch_timeline_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.input_batch_timeline
    ADD CONSTRAINT input_batch_timeline_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: input_batch_timeline input_batch_timeline_paddy_issued_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.input_batch_timeline
    ADD CONSTRAINT input_batch_timeline_paddy_issued_id_fkey FOREIGN KEY (paddy_issued_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE CASCADE;


--
-- Name: interest_calculations interest_calculations_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.interest_calculations
    ADD CONSTRAINT interest_calculations_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: interest_calculations interest_calculations_loan_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.interest_calculations
    ADD CONSTRAINT interest_calculations_loan_id_fkey FOREIGN KEY (loan_id) REFERENCES public.loans(id) ON DELETE CASCADE;


--
-- Name: loans loans_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loans
    ADD CONSTRAINT loans_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: loans loans_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.loans
    ADD CONSTRAINT loans_party_id_fkey FOREIGN KEY (party_id) REFERENCES public.parties(id) ON DELETE SET NULL;


--
-- Name: mill_analysis_records mill_analysis_records_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_analysis_records
    ADD CONSTRAINT mill_analysis_records_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: mill_analysis_records mill_analysis_records_mill_transfer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_analysis_records
    ADD CONSTRAINT mill_analysis_records_mill_transfer_id_fkey FOREIGN KEY (mill_transfer_id) REFERENCES public.mill_transfers(id) ON DELETE CASCADE;


--
-- Name: mill_transfers mill_transfers_paddy_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_transfers
    ADD CONSTRAINT mill_transfers_paddy_batch_id_fkey FOREIGN KEY (paddy_batch_id) REFERENCES public.paddy_batches(id) ON DELETE RESTRICT;


--
-- Name: mill_transfers mill_transfers_paddy_issued_for_production_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_transfers
    ADD CONSTRAINT mill_transfers_paddy_issued_for_production_id_fkey FOREIGN KEY (paddy_issued_for_production_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE RESTRICT;


--
-- Name: mill_transfers mill_transfers_source_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_transfers
    ADD CONSTRAINT mill_transfers_source_event_id_fkey FOREIGN KEY (source_event_id) REFERENCES public.drying_events(id) ON DELETE RESTRICT;


--
-- Name: mill_transfers mill_transfers_source_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.mill_transfers
    ADD CONSTRAINT mill_transfers_source_silo_id_fkey FOREIGN KEY (source_silo_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: paddy_batches paddy_batches_govt_agency_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_batches
    ADD CONSTRAINT paddy_batches_govt_agency_id_fkey FOREIGN KEY (govt_agency_id) REFERENCES public.govt_agencies(id);


--
-- Name: paddy_batches paddy_batches_owner_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_batches
    ADD CONSTRAINT paddy_batches_owner_party_id_fkey FOREIGN KEY (owner_party_id) REFERENCES public.parties(id) ON DELETE SET NULL;


--
-- Name: paddy_intakes paddy_intakes_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_intakes
    ADD CONSTRAINT paddy_intakes_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE CASCADE;


--
-- Name: paddy_intakes paddy_intakes_batti_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_intakes
    ADD CONSTRAINT paddy_intakes_batti_id_fkey FOREIGN KEY (batti_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: paddy_intakes paddy_intakes_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_intakes
    ADD CONSTRAINT paddy_intakes_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: paddy_intakes paddy_intakes_paddy_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_intakes
    ADD CONSTRAINT paddy_intakes_paddy_silo_id_fkey FOREIGN KEY (paddy_silo_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: paddy_intakes paddy_intakes_truck_owner_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_intakes
    ADD CONSTRAINT paddy_intakes_truck_owner_party_id_fkey FOREIGN KEY (truck_owner_party_id) REFERENCES public.parties(id) ON DELETE SET NULL;


--
-- Name: paddy_issued_for_production paddy_issued_for_production_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production
    ADD CONSTRAINT paddy_issued_for_production_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE CASCADE;


--
-- Name: paddy_issued_for_production_delete_actions paddy_issued_for_production_d_paddy_issued_for_production__fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production_delete_actions
    ADD CONSTRAINT paddy_issued_for_production_d_paddy_issued_for_production__fkey FOREIGN KEY (paddy_issued_for_production_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE CASCADE;


--
-- Name: paddy_issued_for_production_delete_actions paddy_issued_for_production_delete_actions_deleted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production_delete_actions
    ADD CONSTRAINT paddy_issued_for_production_delete_actions_deleted_by_fkey FOREIGN KEY (deleted_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: paddy_issued_for_production paddy_issued_for_production_deleted_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production
    ADD CONSTRAINT paddy_issued_for_production_deleted_by_fkey FOREIGN KEY (deleted_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: paddy_issued_for_production paddy_issued_for_production_drying_event_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production
    ADD CONSTRAINT paddy_issued_for_production_drying_event_id_fkey FOREIGN KEY (drying_event_id) REFERENCES public.drying_events(id);


--
-- Name: paddy_issued_for_production paddy_issued_for_production_issued_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_issued_for_production
    ADD CONSTRAINT paddy_issued_for_production_issued_by_fkey FOREIGN KEY (issued_by) REFERENCES auth.users(id) ON DELETE SET NULL;


--
-- Name: paddy_production_issues paddy_production_issues_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_production_issues
    ADD CONSTRAINT paddy_production_issues_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE CASCADE;


--
-- Name: paddy_production_issues paddy_production_issues_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.paddy_production_issues
    ADD CONSTRAINT paddy_production_issues_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: parties parties_updated_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.parties
    ADD CONSTRAINT parties_updated_by_fkey FOREIGN KEY (updated_by) REFERENCES auth.users(id);


--
-- Name: plant_batch_source_allocations plant_batch_source_allocations_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batch_source_allocations
    ADD CONSTRAINT plant_batch_source_allocations_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE RESTRICT;


--
-- Name: plant_batch_source_allocations plant_batch_source_allocations_source_issue_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batch_source_allocations
    ADD CONSTRAINT plant_batch_source_allocations_source_issue_id_fkey FOREIGN KEY (source_issue_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE SET NULL;


--
-- Name: plant_batch_source_allocations plant_batch_source_allocations_source_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batch_source_allocations
    ADD CONSTRAINT plant_batch_source_allocations_source_silo_id_fkey FOREIGN KEY (source_silo_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: plant_batches plant_batches_paddy_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.plant_batches
    ADD CONSTRAINT plant_batches_paddy_batch_id_fkey FOREIGN KEY (paddy_batch_id) REFERENCES public.paddy_batches(id) ON DELETE SET NULL;


--
-- Name: polishing_batch_destinations polishing_batch_destinations_final_rice_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batch_destinations
    ADD CONSTRAINT polishing_batch_destinations_final_rice_silo_id_fkey FOREIGN KEY (final_rice_silo_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: polishing_batch_destinations polishing_batch_destinations_polishing_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batch_destinations
    ADD CONSTRAINT polishing_batch_destinations_polishing_batch_id_fkey FOREIGN KEY (polishing_batch_id) REFERENCES public.polishing_batches(id) ON DELETE CASCADE;


--
-- Name: polishing_batch_polishers polishing_batch_polishers_polisher_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batch_polishers
    ADD CONSTRAINT polishing_batch_polishers_polisher_id_fkey FOREIGN KEY (polisher_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: polishing_batch_polishers polishing_batch_polishers_polishing_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batch_polishers
    ADD CONSTRAINT polishing_batch_polishers_polishing_batch_id_fkey FOREIGN KEY (polishing_batch_id) REFERENCES public.polishing_batches(id) ON DELETE CASCADE;


--
-- Name: polishing_batches polishing_batches_completed_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batches
    ADD CONSTRAINT polishing_batches_completed_by_fkey FOREIGN KEY (completed_by) REFERENCES public.profiles(id) ON DELETE SET NULL;


--
-- Name: polishing_batches polishing_batches_rice_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_batches
    ADD CONSTRAINT polishing_batches_rice_batch_id_fkey FOREIGN KEY (rice_batch_id) REFERENCES public.rice_batches(id) ON DELETE CASCADE;


--
-- Name: polishing_runs polishing_runs_polishing_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_runs
    ADD CONSTRAINT polishing_runs_polishing_batch_id_fkey FOREIGN KEY (polishing_batch_id) REFERENCES public.polishing_batches(id) ON DELETE CASCADE;


--
-- Name: polishing_runs polishing_runs_production_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_runs
    ADD CONSTRAINT polishing_runs_production_run_id_fkey FOREIGN KEY (production_run_id) REFERENCES public.production_runs(id) ON DELETE CASCADE;


--
-- Name: polishing_runs polishing_runs_rice_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_runs
    ADD CONSTRAINT polishing_runs_rice_batch_id_fkey FOREIGN KEY (rice_batch_id) REFERENCES public.rice_batches(id);


--
-- Name: polishing_runs polishing_runs_rice_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.polishing_runs
    ADD CONSTRAINT polishing_runs_rice_silo_id_fkey FOREIGN KEY (rice_silo_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: process_cycle_history process_cycle_history_cooker_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.process_cycle_history
    ADD CONSTRAINT process_cycle_history_cooker_run_id_fkey FOREIGN KEY (cooker_run_id) REFERENCES public.cooker_runs(id) ON DELETE CASCADE;


--
-- Name: process_cycle_history process_cycle_history_dryer_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.process_cycle_history
    ADD CONSTRAINT process_cycle_history_dryer_run_id_fkey FOREIGN KEY (dryer_run_id) REFERENCES public.dryer_runs(id) ON DELETE CASCADE;


--
-- Name: process_cycle_history process_cycle_history_physical_place_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.process_cycle_history
    ADD CONSTRAINT process_cycle_history_physical_place_id_fkey FOREIGN KEY (physical_place_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: procurements procurements_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.procurements
    ADD CONSTRAINT procurements_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE CASCADE;


--
-- Name: procurements procurements_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.procurements
    ADD CONSTRAINT procurements_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: procurements procurements_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.procurements
    ADD CONSTRAINT procurements_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.suppliers(id);


--
-- Name: production_runs production_runs_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.production_runs
    ADD CONSTRAINT production_runs_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id);


--
-- Name: production_runs production_runs_batti_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.production_runs
    ADD CONSTRAINT production_runs_batti_id_fkey FOREIGN KEY (batti_id) REFERENCES public.storage_places(id);


--
-- Name: production_runs production_runs_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.production_runs
    ADD CONSTRAINT production_runs_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: production_runs production_runs_paddy_issued_for_production_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.production_runs
    ADD CONSTRAINT production_runs_paddy_issued_for_production_id_fkey FOREIGN KEY (paddy_issued_for_production_id) REFERENCES public.paddy_issued_for_production(id);


--
-- Name: production_runs production_runs_paddy_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.production_runs
    ADD CONSTRAINT production_runs_paddy_silo_id_fkey FOREIGN KEY (paddy_silo_id) REFERENCES public.storage_places(id);


--
-- Name: production_runs production_runs_rice_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.production_runs
    ADD CONSTRAINT production_runs_rice_silo_id_fkey FOREIGN KEY (rice_silo_id) REFERENCES public.storage_places(id);


--
-- Name: profiles profiles_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.profiles
    ADD CONSTRAINT profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- Name: push_subscriptions push_subscriptions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.push_subscriptions
    ADD CONSTRAINT push_subscriptions_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- Name: rice_batches rice_batches_current_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_current_silo_id_fkey FOREIGN KEY (current_silo_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: rice_batches rice_batches_mill_issued_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_mill_issued_id_fkey FOREIGN KEY (mill_issued_id) REFERENCES public.paddy_issued_for_production(id);


--
-- Name: rice_batches rice_batches_rice_silo_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_rice_silo_id_fkey FOREIGN KEY (rice_silo_id) REFERENCES public.storage_places(id);


--
-- Name: rice_batches rice_batches_source_mill_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_source_mill_batch_id_fkey FOREIGN KEY (source_mill_batch_id) REFERENCES public.paddy_issued_for_production(id) ON DELETE SET NULL;


--
-- Name: rice_batches rice_batches_source_production_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_source_production_run_id_fkey FOREIGN KEY (source_production_run_id) REFERENCES public.production_runs(id) ON DELETE SET NULL;


--
-- Name: rice_batches rice_batches_source_rice_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_batches
    ADD CONSTRAINT rice_batches_source_rice_batch_id_fkey FOREIGN KEY (source_rice_batch_id) REFERENCES public.rice_batches(id) ON DELETE SET NULL;


--
-- Name: rice_sales rice_sales_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_sales
    ADD CONSTRAINT rice_sales_party_id_fkey FOREIGN KEY (party_id) REFERENCES public.parties(id) ON DELETE SET NULL;


--
-- Name: rice_sales rice_sales_production_run_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rice_sales
    ADD CONSTRAINT rice_sales_production_run_id_fkey FOREIGN KEY (production_run_id) REFERENCES public.production_runs(id) ON DELETE CASCADE;


--
-- Name: sales sales_agency_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_agency_id_fkey FOREIGN KEY (agency_id) REFERENCES public.govt_agencies(id);


--
-- Name: sales sales_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE SET NULL;


--
-- Name: sales sales_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: sales sales_customer_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_customer_id_fkey FOREIGN KEY (customer_id) REFERENCES public.customers(id);


--
-- Name: sales sales_party_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.sales
    ADD CONSTRAINT sales_party_id_fkey FOREIGN KEY (party_id) REFERENCES public.parties(id) ON DELETE SET NULL;


--
-- Name: storage_activity_events storage_activity_events_destination_place_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_activity_events
    ADD CONSTRAINT storage_activity_events_destination_place_id_fkey FOREIGN KEY (destination_place_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: storage_activity_events storage_activity_events_physical_place_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_activity_events
    ADD CONSTRAINT storage_activity_events_physical_place_id_fkey FOREIGN KEY (physical_place_id) REFERENCES public.storage_places(id) ON DELETE RESTRICT;


--
-- Name: storage_activity_events storage_activity_events_plant_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_activity_events
    ADD CONSTRAINT storage_activity_events_plant_batch_id_fkey FOREIGN KEY (plant_batch_id) REFERENCES public.plant_batches(id) ON DELETE SET NULL;


--
-- Name: storage_activity_events storage_activity_events_source_place_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_activity_events
    ADD CONSTRAINT storage_activity_events_source_place_id_fkey FOREIGN KEY (source_place_id) REFERENCES public.storage_places(id) ON DELETE SET NULL;


--
-- Name: storage_location_locks storage_location_locks_storage_place_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.storage_location_locks
    ADD CONSTRAINT storage_location_locks_storage_place_id_fkey FOREIGN KEY (storage_place_id) REFERENCES public.storage_places(id) ON DELETE CASCADE;


--
-- Name: supplier_payments supplier_payments_batch_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.supplier_payments
    ADD CONSTRAINT supplier_payments_batch_id_fkey FOREIGN KEY (batch_id) REFERENCES public.paddy_batches(id) ON DELETE SET NULL;


--
-- Name: supplier_payments supplier_payments_created_by_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.supplier_payments
    ADD CONSTRAINT supplier_payments_created_by_fkey FOREIGN KEY (created_by) REFERENCES auth.users(id);


--
-- Name: supplier_payments supplier_payments_supplier_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.supplier_payments
    ADD CONSTRAINT supplier_payments_supplier_id_fkey FOREIGN KEY (supplier_id) REFERENCES public.suppliers(id);


--
-- Name: transaction_audit_log transaction_audit_log_actor_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.transaction_audit_log
    ADD CONSTRAINT transaction_audit_log_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES auth.users(id);


--
-- Name: user_roles user_roles_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_roles
    ADD CONSTRAINT user_roles_user_id_fkey FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;


--
-- Name: user_tab_permissions user_tab_permissions_user_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.user_tab_permissions
    ADD CONSTRAINT user_tab_permissions_user_id_fkey FOREIGN KEY (user_id) REFERENCES public.profiles(id) ON DELETE CASCADE;


--
-- Name: rice_batches Allow authenticated delete on rice_batches; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow authenticated delete on rice_batches" ON public.rice_batches FOR DELETE TO authenticated USING (true);


--
-- Name: rice_batches Allow authenticated insert on rice_batches; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow authenticated insert on rice_batches" ON public.rice_batches FOR INSERT TO authenticated WITH CHECK (true);


--
-- Name: rice_batches Allow authenticated select on rice_batches; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow authenticated select on rice_batches" ON public.rice_batches FOR SELECT TO authenticated USING (true);


--
-- Name: rice_batches Allow authenticated update on rice_batches; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow authenticated update on rice_batches" ON public.rice_batches FOR UPDATE TO authenticated USING (true) WITH CHECK (true);


--
-- Name: godown_lot_inventory Allow authenticated users to manage godown lot inventory; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow authenticated users to manage godown lot inventory" ON public.godown_lot_inventory TO authenticated USING (true);


--
-- Name: godown_lot_inventory Allow authenticated users to view godown lot inventory; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Allow authenticated users to view godown lot inventory" ON public.godown_lot_inventory FOR SELECT TO authenticated USING (true);


--
-- Name: push_subscriptions Users can manage their push subscriptions; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY "Users can manage their push subscriptions" ON public.push_subscriptions TO authenticated USING ((user_id = auth.uid())) WITH CHECK ((user_id = auth.uid()));


--
-- Name: active_unload_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.active_unload_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: active_unload_batches active_unload_batches_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY active_unload_batches_auth_read ON public.active_unload_batches FOR SELECT TO authenticated USING (true);


--
-- Name: active_unload_batches active_unload_batches_auth_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY active_unload_batches_auth_write ON public.active_unload_batches TO authenticated USING (true) WITH CHECK (true);


--
-- Name: active_unload_destinations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.active_unload_destinations ENABLE ROW LEVEL SECURITY;

--
-- Name: active_unload_destinations active_unload_destinations_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY active_unload_destinations_auth_read ON public.active_unload_destinations FOR SELECT TO authenticated USING (true);


--
-- Name: active_unload_destinations active_unload_destinations_auth_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY active_unload_destinations_auth_write ON public.active_unload_destinations TO authenticated USING (true) WITH CHECK (true);


--
-- Name: analysis_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.analysis_records ENABLE ROW LEVEL SECURITY;

--
-- Name: analysis_records analysis_records_delete_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY analysis_records_delete_auth ON public.analysis_records FOR DELETE TO authenticated USING (((created_by = auth.uid()) OR (auth.uid() IS NULL)));


--
-- Name: analysis_records analysis_records_insert_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY analysis_records_insert_auth ON public.analysis_records FOR INSERT TO authenticated WITH CHECK (true);


--
-- Name: analysis_records analysis_records_select_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY analysis_records_select_auth ON public.analysis_records FOR SELECT TO authenticated USING (true);


--
-- Name: analysis_records analysis_records_update_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY analysis_records_update_auth ON public.analysis_records FOR UPDATE TO authenticated USING (true) WITH CHECK (true);


--
-- Name: transaction_audit_log audit_log_select_policy; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY audit_log_select_policy ON public.transaction_audit_log FOR SELECT USING (true);


--
-- Name: batch_audit_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.batch_audit_log ENABLE ROW LEVEL SECURITY;

--
-- Name: batch_audit_log batch_audit_log_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY batch_audit_log_read_all ON public.batch_audit_log FOR SELECT TO authenticated USING (true);


--
-- Name: batch_audit_log batch_audit_log_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY batch_audit_log_write_all ON public.batch_audit_log TO authenticated USING (true) WITH CHECK (true);


--
-- Name: collections; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.collections ENABLE ROW LEVEL SECURITY;

--
-- Name: collections collections_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY collections_read_all ON public.collections FOR SELECT TO authenticated USING (true);


--
-- Name: collections collections_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY collections_write_all ON public.collections TO authenticated USING (true) WITH CHECK (true);


--
-- Name: cooked_plant_batches cooked_batches_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooked_batches_auth_read ON public.cooked_plant_batches FOR SELECT TO authenticated USING (true);


--
-- Name: cooked_plant_batch_sources; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooked_plant_batch_sources ENABLE ROW LEVEL SECURITY;

--
-- Name: cooked_plant_batch_sources cooked_plant_batch_sources_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooked_plant_batch_sources_auth_read ON public.cooked_plant_batch_sources FOR SELECT TO authenticated USING (true);


--
-- Name: cooked_plant_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooked_plant_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_analysis_records cooker_analysis_auth_insert; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_analysis_auth_insert ON public.cooker_analysis_records FOR INSERT TO authenticated WITH CHECK (true);


--
-- Name: cooker_analysis_records cooker_analysis_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_analysis_auth_read ON public.cooker_analysis_records FOR SELECT TO authenticated USING (true);


--
-- Name: cooker_analysis_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_analysis_records ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_holding_entries; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_holding_entries ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_holding_entries cooker_holding_entries_auth_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_holding_entries_auth_all ON public.cooker_holding_entries TO authenticated USING (true) WITH CHECK (true);


--
-- Name: cooker_operation_destinations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_operation_destinations ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_operation_destinations cooker_operation_destinations_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_operation_destinations_auth_read ON public.cooker_operation_destinations FOR SELECT TO authenticated USING (true);


--
-- Name: cooker_operation_sources; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_operation_sources ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_operation_sources cooker_operation_sources_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_operation_sources_auth_read ON public.cooker_operation_sources FOR SELECT TO authenticated USING (true);


--
-- Name: cooker_operations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_operations ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_operations cooker_operations_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_operations_auth_read ON public.cooker_operations FOR SELECT TO authenticated USING (true);


--
-- Name: cooker_plant_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_plant_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_plant_batches cooker_plant_batches_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_plant_batches_auth_read ON public.cooker_plant_batches FOR SELECT TO authenticated USING (true);


--
-- Name: cooker_runs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_runs ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_runs cooker_runs_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_runs_auth_read ON public.cooker_runs FOR SELECT TO authenticated USING (true);


--
-- Name: cooker_unload_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_unload_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_unload_batches cooker_unload_batches_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_unload_batches_auth_read ON public.cooker_unload_batches FOR SELECT TO authenticated USING (true);


--
-- Name: cooker_unload_destinations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cooker_unload_destinations ENABLE ROW LEVEL SECURITY;

--
-- Name: cooker_unload_destinations cooker_unload_destinations_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY cooker_unload_destinations_auth_read ON public.cooker_unload_destinations FOR SELECT TO authenticated USING (true);


--
-- Name: customers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.customers ENABLE ROW LEVEL SECURITY;

--
-- Name: customers customers_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY customers_read_all ON public.customers FOR SELECT TO authenticated USING (true);


--
-- Name: customers customers_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY customers_write_all ON public.customers TO authenticated USING (true) WITH CHECK (true);


--
-- Name: dried_plant_batch_sources; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.dried_plant_batch_sources ENABLE ROW LEVEL SECURITY;

--
-- Name: dried_plant_batch_sources dried_plant_batch_sources_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY dried_plant_batch_sources_auth_read ON public.dried_plant_batch_sources FOR SELECT TO authenticated USING (true);


--
-- Name: dried_plant_batch_sources dried_plant_batch_sources_auth_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY dried_plant_batch_sources_auth_write ON public.dried_plant_batch_sources TO authenticated USING (true) WITH CHECK (true);


--
-- Name: dried_plant_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.dried_plant_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: dried_plant_batches dried_plant_batches_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY dried_plant_batches_auth_read ON public.dried_plant_batches FOR SELECT TO authenticated USING (true);


--
-- Name: dried_plant_batches dried_plant_batches_auth_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY dried_plant_batches_auth_write ON public.dried_plant_batches TO authenticated USING (true) WITH CHECK (true);


--
-- Name: dryer_holding_entries; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.dryer_holding_entries ENABLE ROW LEVEL SECURITY;

--
-- Name: dryer_holding_entries dryer_holding_entries_auth_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY dryer_holding_entries_auth_all ON public.dryer_holding_entries TO authenticated USING (true) WITH CHECK (true);


--
-- Name: dryer_runs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.dryer_runs ENABLE ROW LEVEL SECURITY;

--
-- Name: dryer_runs dryer_runs_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY dryer_runs_auth_read ON public.dryer_runs FOR SELECT TO authenticated USING (true);


--
-- Name: dryer_runs dryer_runs_auth_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY dryer_runs_auth_write ON public.dryer_runs TO authenticated USING (true) WITH CHECK (true);


--
-- Name: drying_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.drying_events ENABLE ROW LEVEL SECURITY;

--
-- Name: drying_events drying_events_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY drying_events_auth_read ON public.drying_events FOR SELECT TO authenticated USING (true);


--
-- Name: drying_events drying_events_auth_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY drying_events_auth_write ON public.drying_events TO authenticated USING (true) WITH CHECK (true);


--
-- Name: expenses; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;

--
-- Name: expenses expenses_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY expenses_read_all ON public.expenses FOR SELECT TO authenticated USING (true);


--
-- Name: expenses expenses_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY expenses_write_all ON public.expenses TO authenticated USING (true) WITH CHECK (true);


--
-- Name: godown_lot_inventory; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.godown_lot_inventory ENABLE ROW LEVEL SECURITY;

--
-- Name: govt_agencies; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.govt_agencies ENABLE ROW LEVEL SECURITY;

--
-- Name: govt_agencies govt_agencies_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY govt_agencies_read_all ON public.govt_agencies FOR SELECT TO authenticated USING (true);


--
-- Name: govt_agencies govt_agencies_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY govt_agencies_write_all ON public.govt_agencies TO authenticated USING (true) WITH CHECK (true);


--
-- Name: govt_obligations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.govt_obligations ENABLE ROW LEVEL SECURITY;

--
-- Name: govt_obligations govt_obligations_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY govt_obligations_read_all ON public.govt_obligations FOR SELECT TO authenticated USING (true);


--
-- Name: govt_obligations govt_obligations_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY govt_obligations_write_all ON public.govt_obligations TO authenticated USING (true) WITH CHECK (true);


--
-- Name: input_batch_timeline; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.input_batch_timeline ENABLE ROW LEVEL SECURITY;

--
-- Name: interest_calculations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.interest_calculations ENABLE ROW LEVEL SECURITY;

--
-- Name: interest_calculations interest_calculations_auth_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY interest_calculations_auth_all ON public.interest_calculations TO authenticated USING (true) WITH CHECK (true);


--
-- Name: inventory; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.inventory ENABLE ROW LEVEL SECURITY;

--
-- Name: inventory inventory_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY inventory_read_all ON public.inventory FOR SELECT TO authenticated USING (true);


--
-- Name: inventory inventory_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY inventory_write_all ON public.inventory TO authenticated USING (true) WITH CHECK (true);


--
-- Name: paddy_issued_for_production issued_paddy_create; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY issued_paddy_create ON public.paddy_issued_for_production FOR INSERT WITH CHECK (true);


--
-- Name: paddy_issued_for_production issued_paddy_delete; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY issued_paddy_delete ON public.paddy_issued_for_production FOR DELETE USING (true);


--
-- Name: paddy_issued_for_production issued_paddy_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY issued_paddy_read ON public.paddy_issued_for_production FOR SELECT USING (true);


--
-- Name: paddy_issued_for_production issued_paddy_update; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY issued_paddy_update ON public.paddy_issued_for_production FOR UPDATE USING (true) WITH CHECK (true);


--
-- Name: loans; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.loans ENABLE ROW LEVEL SECURITY;

--
-- Name: mill_analysis_records mill_analysis_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY mill_analysis_auth_read ON public.mill_analysis_records FOR SELECT TO authenticated USING (true);


--
-- Name: mill_analysis_records; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.mill_analysis_records ENABLE ROW LEVEL SECURITY;

--
-- Name: mill_settings; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.mill_settings ENABLE ROW LEVEL SECURITY;

--
-- Name: mill_transfers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.mill_transfers ENABLE ROW LEVEL SECURITY;

--
-- Name: mill_transfers mill_transfers_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY mill_transfers_auth_read ON public.mill_transfers FOR SELECT TO authenticated USING (true);


--
-- Name: mill_settings ms_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ms_read_all ON public.mill_settings FOR SELECT TO authenticated USING (true);


--
-- Name: mill_settings ms_write_owner; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ms_write_owner ON public.mill_settings FOR UPDATE TO authenticated USING (public.is_owner(auth.uid())) WITH CHECK (public.is_owner(auth.uid()));


--
-- Name: profiles p_ins; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY p_ins ON public.profiles FOR INSERT TO authenticated WITH CHECK ((auth.uid() = id));


--
-- Name: profiles p_ins_service; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY p_ins_service ON public.profiles FOR INSERT TO service_role WITH CHECK (true);


--
-- Name: profiles p_sel; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY p_sel ON public.profiles FOR SELECT TO authenticated USING (true);


--
-- Name: profiles p_upd; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY p_upd ON public.profiles FOR UPDATE TO authenticated USING ((auth.uid() = id));


--
-- Name: paddy_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.paddy_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: paddy_batches paddy_batches_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY paddy_batches_read_all ON public.paddy_batches FOR SELECT TO authenticated USING (true);


--
-- Name: paddy_batches paddy_batches_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY paddy_batches_write_all ON public.paddy_batches TO authenticated USING (true) WITH CHECK (true);


--
-- Name: paddy_intakes; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.paddy_intakes ENABLE ROW LEVEL SECURITY;

--
-- Name: paddy_intakes paddy_intakes_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY paddy_intakes_read_all ON public.paddy_intakes FOR SELECT TO authenticated USING (true);


--
-- Name: paddy_intakes paddy_intakes_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY paddy_intakes_write_all ON public.paddy_intakes TO authenticated USING (true) WITH CHECK (true);


--
-- Name: paddy_issued_for_production; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.paddy_issued_for_production ENABLE ROW LEVEL SECURITY;

--
-- Name: paddy_production_issues; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.paddy_production_issues ENABLE ROW LEVEL SECURITY;

--
-- Name: parties; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.parties ENABLE ROW LEVEL SECURITY;

--
-- Name: pending_issue_activity_states pending_issue_activity_authenticated_access; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY pending_issue_activity_authenticated_access ON public.pending_issue_activity_states USING (true) WITH CHECK (true);


--
-- Name: pending_issue_activity_states; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.pending_issue_activity_states ENABLE ROW LEVEL SECURITY;

--
-- Name: plant_batch_source_allocations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.plant_batch_source_allocations ENABLE ROW LEVEL SECURITY;

--
-- Name: plant_batch_source_allocations plant_batch_source_allocations_auth_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY plant_batch_source_allocations_auth_all ON public.plant_batch_source_allocations TO authenticated USING (true) WITH CHECK (true);


--
-- Name: plant_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.plant_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: plant_batches plant_batches_delete_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY plant_batches_delete_auth ON public.plant_batches FOR DELETE TO authenticated USING (true);


--
-- Name: plant_batches plant_batches_insert_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY plant_batches_insert_auth ON public.plant_batches FOR INSERT TO authenticated WITH CHECK (true);


--
-- Name: plant_batches plant_batches_select_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY plant_batches_select_auth ON public.plant_batches FOR SELECT TO authenticated USING (true);


--
-- Name: plant_batches plant_batches_update_auth; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY plant_batches_update_auth ON public.plant_batches FOR UPDATE TO authenticated USING (true) WITH CHECK (true);


--
-- Name: polishing_batch_destinations; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.polishing_batch_destinations ENABLE ROW LEVEL SECURITY;

--
-- Name: polishing_batch_destinations polishing_batch_destinations_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_batch_destinations_read_all ON public.polishing_batch_destinations FOR SELECT USING (true);


--
-- Name: polishing_batch_destinations polishing_batch_destinations_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_batch_destinations_write_all ON public.polishing_batch_destinations USING (true) WITH CHECK (true);


--
-- Name: polishing_batch_polishers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.polishing_batch_polishers ENABLE ROW LEVEL SECURITY;

--
-- Name: polishing_batch_polishers polishing_batch_polishers_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_batch_polishers_read_all ON public.polishing_batch_polishers FOR SELECT USING (true);


--
-- Name: polishing_batch_polishers polishing_batch_polishers_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_batch_polishers_write_all ON public.polishing_batch_polishers USING (true) WITH CHECK (true);


--
-- Name: polishing_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.polishing_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: polishing_batches polishing_batches_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_batches_read_all ON public.polishing_batches FOR SELECT USING (true);


--
-- Name: polishing_batches polishing_batches_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_batches_write_all ON public.polishing_batches USING (true) WITH CHECK (true);


--
-- Name: polishing_runs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.polishing_runs ENABLE ROW LEVEL SECURITY;

--
-- Name: polishing_runs polishing_runs_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_runs_read_all ON public.polishing_runs FOR SELECT USING (true);


--
-- Name: polishing_runs polishing_runs_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY polishing_runs_write_all ON public.polishing_runs USING (true) WITH CHECK (true);


--
-- Name: paddy_production_issues ppi_read_write; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ppi_read_write ON public.paddy_production_issues TO authenticated USING (true) WITH CHECK (true);


--
-- Name: process_cycle_history; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.process_cycle_history ENABLE ROW LEVEL SECURITY;

--
-- Name: process_cycle_history process_cycle_history_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY process_cycle_history_auth_read ON public.process_cycle_history FOR SELECT TO authenticated USING (true);


--
-- Name: procurements; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.procurements ENABLE ROW LEVEL SECURITY;

--
-- Name: procurements procurements_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY procurements_read_all ON public.procurements FOR SELECT TO authenticated USING (true);


--
-- Name: procurements procurements_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY procurements_write_all ON public.procurements TO authenticated USING (true) WITH CHECK (true);


--
-- Name: production_runs; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.production_runs ENABLE ROW LEVEL SECURITY;

--
-- Name: production_runs production_runs_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_runs_read_all ON public.production_runs FOR SELECT TO authenticated USING (true);


--
-- Name: production_runs production_runs_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY production_runs_write_all ON public.production_runs TO authenticated USING (true) WITH CHECK (true);


--
-- Name: profiles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;

--
-- Name: push_alarm_deliveries; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.push_alarm_deliveries ENABLE ROW LEVEL SECURITY;

--
-- Name: push_subscriptions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.push_subscriptions ENABLE ROW LEVEL SECURITY;

--
-- Name: rice_batches; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.rice_batches ENABLE ROW LEVEL SECURITY;

--
-- Name: rice_sales; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.rice_sales ENABLE ROW LEVEL SECURITY;

--
-- Name: rice_sales rice_sales_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY rice_sales_read_all ON public.rice_sales FOR SELECT USING (true);


--
-- Name: rice_sales rice_sales_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY rice_sales_write_all ON public.rice_sales USING (true) WITH CHECK (true);


--
-- Name: sales; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.sales ENABLE ROW LEVEL SECURITY;

--
-- Name: sales sales_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sales_read_all ON public.sales FOR SELECT TO authenticated USING (true);


--
-- Name: sales sales_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY sales_write_all ON public.sales TO authenticated USING (true) WITH CHECK (true);


--
-- Name: storage_activity_events; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.storage_activity_events ENABLE ROW LEVEL SECURITY;

--
-- Name: storage_activity_events storage_activity_events_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY storage_activity_events_auth_read ON public.storage_activity_events FOR SELECT TO authenticated USING (true);


--
-- Name: storage_location_locks; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.storage_location_locks ENABLE ROW LEVEL SECURITY;

--
-- Name: storage_location_locks storage_location_locks_auth_read; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY storage_location_locks_auth_read ON public.storage_location_locks FOR SELECT TO authenticated USING (true);


--
-- Name: storage_places; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.storage_places ENABLE ROW LEVEL SECURITY;

--
-- Name: storage_places storage_places_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY storage_places_read_all ON public.storage_places FOR SELECT TO authenticated USING (true);


--
-- Name: storage_places storage_places_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY storage_places_write_all ON public.storage_places TO authenticated USING (true) WITH CHECK (true);


--
-- Name: supplier_payments; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.supplier_payments ENABLE ROW LEVEL SECURITY;

--
-- Name: supplier_payments supplier_payments_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY supplier_payments_read_all ON public.supplier_payments FOR SELECT TO authenticated USING (true);


--
-- Name: supplier_payments supplier_payments_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY supplier_payments_write_all ON public.supplier_payments TO authenticated USING (true) WITH CHECK (true);


--
-- Name: suppliers; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.suppliers ENABLE ROW LEVEL SECURITY;

--
-- Name: suppliers suppliers_read_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY suppliers_read_all ON public.suppliers FOR SELECT TO authenticated USING (true);


--
-- Name: suppliers suppliers_write_all; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY suppliers_write_all ON public.suppliers TO authenticated USING (true) WITH CHECK (true);


--
-- Name: transaction_audit_log; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.transaction_audit_log ENABLE ROW LEVEL SECURITY;

--
-- Name: user_roles ur_ins_service; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ur_ins_service ON public.user_roles FOR INSERT TO service_role WITH CHECK (true);


--
-- Name: user_roles ur_mgr; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ur_mgr ON public.user_roles TO authenticated USING (public.is_owner(auth.uid())) WITH CHECK (public.is_owner(auth.uid()));


--
-- Name: user_roles ur_sel; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY ur_sel ON public.user_roles FOR SELECT TO authenticated USING (true);


--
-- Name: user_roles; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;

--
-- Name: user_tab_permissions; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.user_tab_permissions ENABLE ROW LEVEL SECURITY;

--
-- Name: user_tab_permissions user_tab_permissions_read_own_or_owner; Type: POLICY; Schema: public; Owner: -
--

CREATE POLICY user_tab_permissions_read_own_or_owner ON public.user_tab_permissions FOR SELECT TO authenticated USING (((user_id = auth.uid()) OR public.is_owner(auth.uid())));


--
-- PostgreSQL database dump complete
--


