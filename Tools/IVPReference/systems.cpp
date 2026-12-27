// Independent Windows C++ reference for the Swift public-command tests.
#include "PADIVP.h"
#include <cstdio>
#include <cstdlib>

static void check(int ok) { if (!ok) std::abort(); }
static PADIVPSurface *box(float x, float y, float z) {
    PADIVPVector p[8];
    for (int i=0; i<8; ++i) p[i] = {i&1 ? x:-x, i&2 ? y:-y, i&4 ? z:-z};
    int count = 8;
    auto *shape = PADIVPBuild(p,8,&count,1);
    check(shape != nullptr);
    return shape;
}
int main() {
    std::puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts");
    for (int pass=0; pass<14; ++pass) {
        auto *s = PADIVPCreate({0,0,-800},.015f);
        auto *shape = box(8,8,8);
        auto *floor = box(2000,2000,8);
        int n = pass<3 ? 2 : ((pass==11 || pass==13) ? 4 : 3);
        PADIVPBody a{};
        a.mass=12; a.inertia={.33f,.33f,.33f}; a.pose.rotation.w=1; a.collision=1;
        if (pass==6) {
            auto g = a; g.immovable=1; g.pose.origin.z=-8;
            check(PADIVPAdd(s,0,floor,&g));
        }
        for (int k=0;k<n;k++) {
            auto b=a;
            b.pose.origin={24.f*k,0,48};
            if (pass==0 && k==1) { b.pose.velocity={0,70,-25}; b.pose.spin={5,10,20}; }
            if (pass==1 && k==1) b.pose.velocity={60,25,0};
            if (pass==2 && k==1) b.pose.velocity.x=75;
            if (pass==3 && k==2) b.pose.velocity={80,20,-15};
            if (pass==5) { b.pose.origin.x=32.f*k; if(k==0) b.pose.velocity.x=900; }
            if (pass==6) { b.pose.origin={0,0,8.5f+16.5f*k}; b.gravity=1; }
            if (pass==7 && k==2) b.pose.velocity={0,45,0};
            if (pass==8) { b.gravity=k>0; if(k==0) b.immovable=1; }
            if (pass==9 && k==0) b.pose.velocity={-70,25,10};
            if (pass>=10 && pass<=12) {
                b.mass=6.f*(k+1);
                b.inertia={.15f*(k+1),.16f*(k+1),.19f*(k+1)};
                if (k==n-1) { b.pose.velocity={50,34,-16}; b.pose.spin={17,-11,27}; }
            }
            if (pass==13) { b.pose.origin.x=20.f*k; if (k==0) b.pose.velocity.x=1900; }
            check(PADIVPAdd(s,k+1,shape,&b));
        }
        auto fix=[&](int i) { check(PADIVPAttachFixed(s,i,i+1,{24,0,0},{0,0,0,1})); };
        auto rope=[&](int i,float low,float high) {
            check(PADIVPAttachRope(s,i,i+1,{},{},low,high));
        };
        if (pass==0) fix(1);
        if (pass==1) check(PADIVPAttachRope(s,1,2,{3,4,0},{-3,4,0},18,18));
        if (pass==2) rope(1,12,30);
        if (pass==3) { fix(1); rope(2,24,24); }
        if (pass==7) { fix(1); fix(2); }
        if (pass==8) { rope(1,24,24); rope(2,24,24); }
        if (pass==9) { rope(1,24,24); fix(2); }
        if (pass==10) {
            check(PADIVPAttachRope(s,2,3,{3,4,1},{-3,4,1},18,18));
            fix(1);
        }
        if (pass==11) { fix(3); rope(2,24,24); fix(1); }
        if (pass==12) { // Two rods share the first core. Attach the longer one first.
            check(PADIVPAttachRope(s,1,3,{},{},48,48));
            rope(1,24,24);
        }
        for (int tick=1;tick<=120;tick++) {
            PADIVPPose state[4]{};
            check(PADIVPAdvance(s,state,n));
            int contacts=PADIVPContacts(s,nullptr,0);
            for (int k=0;k<n;k++) {
                const auto &x=state[k];
                auto p=x.origin,v=x.velocity,w=x.spin;
                auto q=x.rotation;
                std::printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d\n",
                    pass*10+k,tick,p.x,p.y,p.z,v.x,v.y,v.z,w.x,w.y,w.z,q.x,q.y,q.z,q.w,x.sleeping,contacts);
            }
        }
        PADIVPDestroy(s);
        PADIVPFreeSurface(shape);
        PADIVPFreeSurface(floor);
    }
}
