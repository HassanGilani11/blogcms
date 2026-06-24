-- ==========================================
-- BLOGCMS CONSOLIDATED DATABASE SETUP SCRIPT
-- ==========================================
-- This script initializes the entire database schema for BlogCMS.
-- Run this in your Supabase SQL Editor for your New Project/Organization.

-- ------------------------------------------
-- 1. EXTENSIONS & FUNCTIONS
-- ------------------------------------------
-- Enable UUID extension
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Function to automatically update the updated_at timestamp column
CREATE OR REPLACE FUNCTION public.update_modified_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = timezone('utc'::text, now());
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- ------------------------------------------
-- 2. CREATE TABLES
-- ------------------------------------------

-- Table: profiles
CREATE TABLE IF NOT EXISTS public.profiles (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    full_name TEXT,
    email TEXT,
    role TEXT DEFAULT 'subscriber',
    avatar_url TEXT,
    professional_bio TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    CONSTRAINT profiles_role_check CHECK (role IN ('super admin', 'admin', 'editor', 'author', 'subscriber', 'user'))
);

-- Table: posts
CREATE TABLE IF NOT EXISTS public.posts (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    slug TEXT UNIQUE NOT NULL,
    content TEXT,
    excerpt TEXT,
    status TEXT DEFAULT 'draft' CHECK (status IN ('draft', 'published')),
    author_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
    featured_image_url TEXT,
    gallery_image_url TEXT,
    allow_comments BOOLEAN DEFAULT true,
    view_count INTEGER DEFAULT 0,
    published_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    deleted_at TIMESTAMP WITH TIME ZONE
);

-- Table: categories
CREATE TABLE IF NOT EXISTS public.categories (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    slug TEXT UNIQUE NOT NULL,
    description TEXT,
    icon_url TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

-- Table: post_categories (Many-to-Many Join Table)
CREATE TABLE IF NOT EXISTS public.post_categories (
    post_id UUID REFERENCES public.posts(id) ON DELETE CASCADE,
    category_id UUID REFERENCES public.categories(id) ON DELETE CASCADE,
    PRIMARY KEY (post_id, category_id)
);

-- Table: tags
CREATE TABLE IF NOT EXISTS public.tags (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT UNIQUE NOT NULL,
    slug TEXT UNIQUE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

-- Table: post_tags (Many-to-Many Join Table)
CREATE TABLE IF NOT EXISTS public.post_tags (
    post_id UUID REFERENCES public.posts(id) ON DELETE CASCADE,
    tag_id UUID REFERENCES public.tags(id) ON DELETE CASCADE,
    PRIMARY KEY (post_id, tag_id)
);

-- Table: comments
CREATE TABLE IF NOT EXISTS public.comments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    post_id UUID REFERENCES public.posts(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    email TEXT NOT NULL,
    content TEXT NOT NULL,
    status TEXT DEFAULT 'pending' CHECK (status IN ('approved', 'pending', 'spam', 'trash')),
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL
);

-- Table: post_likes
CREATE TABLE IF NOT EXISTS public.post_likes (
    post_id UUID REFERENCES public.posts(id) ON DELETE CASCADE not null,
    user_id UUID REFERENCES public.profiles(id) ON DELETE CASCADE not null,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) not null,
    PRIMARY KEY (post_id, user_id)
);

-- Table: site_settings (Single-row table)
CREATE TABLE IF NOT EXISTS public.site_settings (
    id BIGINT PRIMARY KEY DEFAULT 1,
    site_name TEXT DEFAULT 'BlogCMS',
    admin_email TEXT,
    site_description TEXT,
    meta_title TEXT,
    meta_description TEXT,
    keywords TEXT,
    facebook_url TEXT,
    twitter_url TEXT,
    instagram_url TEXT,
    linkedin_url TEXT,
    youtube_url TEXT,
    github_url TEXT,
    maintenance_mode BOOLEAN DEFAULT false,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT timezone('utc'::text, now()) NOT NULL,
    CONSTRAINT single_row CHECK (id = 1)
);

-- ------------------------------------------
-- 3. INSERT DEFAULT RECORDS
-- ------------------------------------------
-- Seed site_settings
INSERT INTO public.site_settings (id, site_name)
VALUES (1, 'BlogCMS')
ON CONFLICT (id) DO NOTHING;

-- ------------------------------------------
-- 4. CREATE TRIGGERS (Auto-update updated_at)
-- ------------------------------------------
-- Profiles trigger
DROP TRIGGER IF EXISTS update_profiles_modtime ON public.profiles;
CREATE TRIGGER update_profiles_modtime
    BEFORE UPDATE ON public.profiles
    FOR EACH ROW EXECUTE PROCEDURE public.update_modified_column();

-- Posts trigger
DROP TRIGGER IF EXISTS update_posts_modtime ON public.posts;
CREATE TRIGGER update_posts_modtime
    BEFORE UPDATE ON public.posts
    FOR EACH ROW EXECUTE PROCEDURE public.update_modified_column();

-- Categories trigger
DROP TRIGGER IF EXISTS update_categories_modtime ON public.categories;
CREATE TRIGGER update_categories_modtime
    BEFORE UPDATE ON public.categories
    FOR EACH ROW EXECUTE PROCEDURE public.update_modified_column();

-- Tags trigger
DROP TRIGGER IF EXISTS update_tags_modtime ON public.tags;
CREATE TRIGGER update_tags_modtime
    BEFORE UPDATE ON public.tags
    FOR EACH ROW EXECUTE PROCEDURE public.update_modified_column();

-- Site Settings trigger
DROP TRIGGER IF EXISTS update_site_settings_modtime ON public.site_settings;
CREATE TRIGGER update_site_settings_modtime
    BEFORE UPDATE ON public.site_settings
    FOR EACH ROW EXECUTE PROCEDURE public.update_modified_column();

-- ------------------------------------------
-- 5. PROFILE SYNC TRIGGER (On Signup)
-- ------------------------------------------
-- Automatically create profile records when users sign up or are invited
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO public.profiles (id, email, full_name, role)
    VALUES (
        NEW.id,
        NEW.email,
        COALESCE(NEW.raw_user_meta_data->>'full_name', ''),
        COALESCE(NEW.raw_user_meta_data->>'role', 'subscriber')
    )
    ON CONFLICT (id) DO UPDATE
    SET email = EXCLUDED.email,
        full_name = COALESCE(EXCLUDED.full_name, profiles.full_name);
    RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
    AFTER INSERT ON auth.users
    FOR EACH ROW EXECUTE PROCEDURE public.handle_new_user();

-- ------------------------------------------
-- 6. SECURITY HELPER FUNCTION (is_admin)
-- ------------------------------------------
-- Robust is_admin check bypasses RLS using SECURITY DEFINER and checks roles
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean AS $$
BEGIN
    -- Bypass check for service_role keys (Next.js admin client backend operations)
    IF (current_setting('role', true) = 'service_role' OR auth.role() = 'service_role') THEN
        RETURN true;
    END IF;

    -- Look up role in profiles table
    RETURN EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id = auth.uid()
        AND lower(role) IN ('admin', 'super admin', 'editor')
    );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ------------------------------------------
-- 7. INCREMENT VIEWS RPC FUNCTION
-- ------------------------------------------
CREATE OR REPLACE FUNCTION increment_post_views(post_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
    UPDATE public.posts
    SET view_count = COALESCE(view_count, 0) + 1
    WHERE id = post_id;
END;
$$;

-- ------------------------------------------
-- 8. ROW LEVEL SECURITY & POLICIES
-- ------------------------------------------

-- Enable RLS on all tables
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.posts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.post_categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.tags ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.post_tags ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.comments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.post_likes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.site_settings ENABLE ROW LEVEL SECURITY;

-- Clean existing policies (just in case they overlap during re-runs)
DROP POLICY IF EXISTS "Admins manage profiles" ON public.profiles;
DROP POLICY IF EXISTS "Public view profiles" ON public.profiles;
DROP POLICY IF EXISTS "Users update own profile" ON public.profiles;

DROP POLICY IF EXISTS "Public view published posts" ON public.posts;
DROP POLICY IF EXISTS "Admins manage all posts" ON public.posts;

DROP POLICY IF EXISTS "Public view categories" ON public.categories;
DROP POLICY IF EXISTS "Admins manage categories" ON public.categories;

DROP POLICY IF EXISTS "Public view post_categories" ON public.post_categories;
DROP POLICY IF EXISTS "Admins manage post_categories" ON public.post_categories;

DROP POLICY IF EXISTS "Public view tags" ON public.tags;
DROP POLICY IF EXISTS "Admins manage tags" ON public.tags;

DROP POLICY IF EXISTS "Public view post_tags" ON public.post_tags;
DROP POLICY IF EXISTS "Admins manage post_tags" ON public.post_tags;

DROP POLICY IF EXISTS "Allow guest comments" ON public.comments;
DROP POLICY IF EXISTS "Allow public to see approved comments" ON public.comments;
DROP POLICY IF EXISTS "Allow admins to manage comments" ON public.comments;

DROP POLICY IF EXISTS "Users can view all likes" ON public.post_likes;
DROP POLICY IF EXISTS "Users can insert their own likes" ON public.post_likes;
DROP POLICY IF EXISTS "Users can delete their own likes" ON public.post_likes;

DROP POLICY IF EXISTS "Allow public read access" ON public.site_settings;
DROP POLICY IF EXISTS "Allow admin update access" ON public.site_settings;
DROP POLICY IF EXISTS "Allow admin insert access" ON public.site_settings;

-- A. Profiles Policies
CREATE POLICY "Admins manage profiles" ON public.profiles FOR ALL USING (public.is_admin());
CREATE POLICY "Public view profiles" ON public.profiles FOR SELECT USING (true);
CREATE POLICY "Users update own profile" ON public.profiles FOR UPDATE USING (auth.uid() = id);

-- B. Posts Policies
CREATE POLICY "Public view published posts" ON public.posts FOR SELECT 
    USING (status = 'published' AND deleted_at IS NULL);
CREATE POLICY "Admins manage all posts" ON public.posts FOR ALL 
    USING (public.is_admin()) WITH CHECK (public.is_admin());

-- C. Categories Policies
CREATE POLICY "Public view categories" ON public.categories FOR SELECT USING (true);
CREATE POLICY "Admins manage categories" ON public.categories FOR ALL 
    USING (public.is_admin()) WITH CHECK (public.is_admin());

-- D. Post Categories Policies
CREATE POLICY "Public view post_categories" ON public.post_categories FOR SELECT USING (true);
CREATE POLICY "Admins manage post_categories" ON public.post_categories FOR ALL 
    USING (public.is_admin()) WITH CHECK (public.is_admin());

-- E. Tags Policies
CREATE POLICY "Public view tags" ON public.tags FOR SELECT USING (true);
CREATE POLICY "Admins manage tags" ON public.tags FOR ALL 
    USING (public.is_admin()) WITH CHECK (public.is_admin());

-- F. Post Tags Policies
CREATE POLICY "Public view post_tags" ON public.post_tags FOR SELECT USING (true);
CREATE POLICY "Admins manage post_tags" ON public.post_tags FOR ALL 
    USING (public.is_admin()) WITH CHECK (public.is_admin());

-- G. Comments Policies
CREATE POLICY "Allow guest comments" ON public.comments FOR INSERT WITH CHECK (true);
CREATE POLICY "Allow public to see approved comments" ON public.comments FOR SELECT USING (status = 'approved');
CREATE POLICY "Allow admins to manage comments" ON public.comments FOR ALL USING (public.is_admin());

-- H. Post Likes Policies
CREATE POLICY "Users can view all likes" ON public.post_likes FOR SELECT USING (true);
CREATE POLICY "Users can insert their own likes" ON public.post_likes FOR INSERT WITH CHECK (auth.uid() = user_id);
CREATE POLICY "Users can delete their own likes" ON public.post_likes FOR DELETE USING (auth.uid() = user_id);

-- I. Site Settings Policies
CREATE POLICY "Allow public read access" ON public.site_settings FOR SELECT USING (true);
CREATE POLICY "Allow admin update access" ON public.site_settings FOR UPDATE USING (public.is_admin());
CREATE POLICY "Allow admin insert access" ON public.site_settings FOR INSERT WITH CHECK (public.is_admin());

-- ------------------------------------------
-- 9. STORAGE INITIALIZATION & POLICIES
-- ------------------------------------------
-- Insert BlogCMS bucket if not exists
INSERT INTO storage.buckets (id, name, public)
VALUES ('BlogCMS', 'BlogCMS', true)
ON CONFLICT (id) DO NOTHING;

-- Clean existing storage policies (just in case)
DROP POLICY IF EXISTS "Public select objects" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated upload objects" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated update objects" ON storage.objects;
DROP POLICY IF EXISTS "Authenticated delete objects" ON storage.objects;

-- Create policies for BlogCMS Storage bucket
CREATE POLICY "Public select objects" ON storage.objects FOR SELECT 
    USING (bucket_id = 'BlogCMS');

CREATE POLICY "Authenticated upload objects" ON storage.objects FOR INSERT 
    WITH CHECK (bucket_id = 'BlogCMS' AND auth.role() = 'authenticated');

CREATE POLICY "Authenticated update objects" ON storage.objects FOR UPDATE 
    USING (bucket_id = 'BlogCMS' AND auth.role() = 'authenticated');

CREATE POLICY "Authenticated delete objects" ON storage.objects FOR DELETE 
    USING (bucket_id = 'BlogCMS' AND auth.role() = 'authenticated');

-- Reload Schema Cache
NOTIFY pgrst, 'reload schema';
