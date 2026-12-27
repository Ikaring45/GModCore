#include "PADIVP.h"
#include <cstdio>
#include <cstdlib>

static PADIVPSurface *hull(float x,float y,float z) {
    PADIVPVector corners[8];
    for (int i=0;i<8;i++) corners[i]={(i&1)?x:-x,(i&2)?y:-y,(i&4)?z:-z};
    int count=8;
    return PADIVPBuild(corners,count,&count,1);
}
static void check(int r) { if(!r) std::abort(); }
int main() {
    puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts");
    for(int test=0;test<3;++test) {
        auto scene=PADIVPCreate({0,0,-800},.015f);
        auto shape=hull(8,8,8);
        auto bar=hull(32,2,2);
        PADIVPBody a{};
        a.mass=12;a.inertia={.33f,.33f,.33f};a.pose.rotation.w=1;
        a.collision=1;
        auto b=a;
        a.pose.origin.x=-32;b.pose.origin.x=32;
        a.pose.velocity.x=4000;b.pose.velocity.x=-4000;
        if(test==1) { a.pose.velocity.x=220;b.pose.velocity.x=-100; }
        if(test==2) {
            a.pose.origin={0,0,0};a.pose.velocity={0,0,0};
            b.pose.origin={20,20,0};b.pose.velocity={0,0,0};
            a.pose.spin.z=4500;
        }
        check(PADIVPAdd(scene,1,test==2?bar:shape,&a));
        check(PADIVPAdd(scene,2,shape,&b));
        for(int step=1;step<=24;++step) {
            PADIVPPose body[2]{};
            check(PADIVPAdvance(scene,body,2));
            for(int i=0;i<2;++i) {
                auto &x=body[i];auto q=x.rotation;
                printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d\n",
                    2*test+i,step,x.origin.x,x.origin.y,x.origin.z,x.velocity.x,x.velocity.y,x.velocity.z,x.spin.x,x.spin.y,x.spin.z,
                    q.x,q.y,q.z,q.w,x.sleeping,PADIVPContacts(scene,nullptr,0));
            }
        }
        PADIVPDestroy(scene);
        PADIVPFreeSurface(shape);
        PADIVPFreeSurface(bar);
    }
}
