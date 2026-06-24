import { createServerClient } from '@supabase/ssr'
import { NextResponse, type NextRequest } from 'next/server'

export async function updateSession(request: NextRequest) {
    let supabaseResponse = NextResponse.next({
        request,
    })

    const supabase = createServerClient(
        process.env.NEXT_PUBLIC_SUPABASE_URL!,
        process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_DEFAULT_KEY!,
        {
            cookies: {
                getAll() {
                    return request.cookies.getAll()
                },
                setAll(cookiesToSet) {
                    cookiesToSet.forEach(({ name, value, options }) => request.cookies.set(name, value))
                    supabaseResponse = NextResponse.next({
                        request,
                    })
                    cookiesToSet.forEach(({ name, value, options }) =>
                        supabaseResponse.cookies.set(name, value, options)
                    )
                },
            },
        }
    )

    // IMPORTANT: Avoid writing any logic between createServerClient and
    // supabase.auth.getUser(). A simple mistake can make it very hard to debug
    // auth issues.

    let user = null;
    try {
        const { data } = await supabase.auth.getUser();
        user = data.user;
    } catch (error) {
        console.error("Middleware Auth Error:", error);
    }

    // Check maintenance mode
    let isMaintenanceMode = false;
    try {
        const { data: settings } = await supabase
            .from('site_settings')
            .select('maintenance_mode')
            .eq('id', 1)
            .single();
        isMaintenanceMode = settings?.maintenance_mode || false;
    } catch (error) {
        console.error("Middleware Site Settings Error:", error);
    }

    const isMaintenancePage = request.nextUrl.pathname === '/maintenance'
    const isAdminRoute = request.nextUrl.pathname.startsWith('/admin')
    const isAuthRoute = request.nextUrl.pathname === '/login' || request.nextUrl.pathname === '/register'
    const isStaticAsset = request.nextUrl.pathname.match(/\.(png|jpg|jpeg|gif|svg|ico|css|js)$/)

    if (isMaintenanceMode) {
        // Redirect to maintenance if it's not an admin, auth, static asset, or the maintenance page itself
        if (!isAdminRoute && !isAuthRoute && !isMaintenancePage && !isStaticAsset) {
            return NextResponse.redirect(new URL('/maintenance', request.url))
        }
    } else {
        // If maintenance mode is OFF but user is ON the maintenance page, redirect home
        if (isMaintenancePage) {
            return NextResponse.redirect(new URL('/', request.url))
        }
    }

    // Protected /admin routes
    if (isAdminRoute) {
        if (!user) {
            return NextResponse.redirect(new URL('/login?message=authentication_required', request.url))
        }

        // Check profile role
        let role = null;
        try {
            const { data: profile } = await supabase
                .from('profiles')
                .select('role')
                .eq('id', user.id)
                .single();
            role = profile?.role?.toLowerCase();
        } catch (error) {
            console.error("Middleware Profile Role Check Error:", error);
        }

        console.log("Middleware: Admin Route Access Logic", {
            userId: user.id,
            foundRole: role
        })

        if (role !== 'admin' && role !== 'super admin') {
            console.log("Middleware: Access Denied. Redirecting to login.")
            return NextResponse.redirect(new URL('/login?error=admin_access_required', request.url))
        }
    }

    // Redirect logged in users away from auth pages ONLY if they are admins trying to go back to login
    // or if we just want a cleaner experience. 
    if (user && (request.nextUrl.pathname === '/login' || request.nextUrl.pathname === '/register')) {
        // If the user arrived here because they lacked admin rights, let them see the login page
        // even if they have an existing session (this allows them to sign in with a different account).
        if (request.nextUrl.searchParams.get('error') === 'admin_access_required') {
            return supabaseResponse
        }

        let role = null;
        try {
            const { data: profile } = await supabase
                .from('profiles')
                .select('role')
                .eq('id', user.id)
                .single();
            role = profile?.role?.toLowerCase();
        } catch (error) {
            console.error("Middleware Auth Route Profile Check Error:", error);
        }

        if (role === 'admin' || role === 'super admin') {
            return NextResponse.redirect(new URL('/admin/dashboard', request.url))
        }
        // If they are a normal user, they don't need the login page, so send them home
        return NextResponse.redirect(new URL('/', request.url))
    }

    return supabaseResponse
}
