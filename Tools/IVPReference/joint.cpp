#include "PADIVP.h"
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <cstring>
static PADIVPSurface *box(float a,float b,float c){
    PADIVPVector points[8];int n=8;
    for(int i=0;i<8;i++)points[i]={(i&1)?a:-a,(i&2)?b:-b,(i&4)?c:-c};
    return PADIVPBuild(points,8,&n,1);
}
static void check(int r){if(!r) std::abort();}
int main(){
    puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw");
    for(int pass=0;pass<3;pass++){
        auto *s=PADIVPCreate({0,0,-800},.015f);
        auto *shape=box(3,3,10);
        PADIVPBody b{};b.mass=12;b.inertia={.33f,.33f,.33f};
        b.pose.rotation.w=1;b.collision=1;b.pose.origin.z=10;
        check(PADIVPAdd(s,1,shape,&b));
        b.pose.origin.z=-10;b.pose.velocity.y=100;
        if(pass==2)b.pose.spin={40,20,30};
        check(PADIVPAdd(s,2,shape,&b));
        PADIVPJoint joint{};
        joint.parentAnchor.z=-10;joint.childAnchor.z=10;
        joint.parentRotation.w=joint.childRotation.w=1;
        joint.x={-90,90,0,0};
        if(pass!=1) { joint.y={-45,45,0,0}; joint.z={-60,60,0,0}; }
        joint.disableCollision=1;
        check(PADIVPAttachJoint(s,1,2,&joint));
        for(int i=1;i<=40;++i){
            PADIVPPose v[2]{};check(PADIVPAdvance(s,v,2));
            auto &x=v[0];auto q=x.rotation;
            printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g\n",pass,i,x.origin.x,x.origin.y,x.origin.z,x.velocity.x,x.velocity.y,x.velocity.z,x.spin.x,x.spin.y,x.spin.z,q.x,q.y,q.z,q.w);
        }
        PADIVPDestroy(s);PADIVPFreeSurface(shape);
    }
}
